import Foundation

/// Builds the command-bar sections.
@MainActor
struct LazySearchOptionsBuilder {
  let model: LazySearchModel

  private var snapshot: LazySearchSnapshot { model.snapshot }
  private var text: String { model.text }
  private var openInSide: Bool { model.openInSide }

  func build() -> [LazySearchSection] {
    if let filter = model.filterValue, filter.hasSeparateStructure {
      switch filter {
      case .omnibox, .dataStore: return []
      case .ai: return rewordSections()
      case .history: return historySections()
      case .newDocs: return newDocsSections()
      case .command, .commandCategory: return paletteSections(filter)
      }
    }
    return defaultSections()
  }

  // MARK: - Default mode

  private func defaultSections() -> [LazySearchSection] {
    let lowercased = text.lowercased()
    let isBlank = lowercased.isEmpty
    let walkthroughPages = snapshot.walkthroughOnPagesStep
    var sections: [LazySearchSection] = []

    if let omnibox = omniboxSection() { sections.append(omnibox) }


    if !text.isEmpty {
      if let goTo = goToText() { sections.append(goToSection(goTo)) }
      sections.append(searchSection())
    }

    // ⌥⌘N's bar: the applets whose name or site matches, above the pages (picked, the applet itself pops out, not a copy).
    let applets = matchingApplets()
    if !applets.isEmpty { sections.append(section("Applets", applets.map(appletOption))) }

    let topHits = self.topHits(isBlank: isBlank)
    if !topHits.hits.isEmpty, !walkthroughPages {
      sections.append(section(topHits.title, topHits.hits.map { topHitOption($0, section: topHits.title) }))
    }

    if let read = readSection(shown: Set(topHits.hits.map(\.url))), !walkthroughPages { sections.append(read) }

    // Commands: up to 3, enabled first then by priority.
    let terms = lowercased.split(separator: " ", omittingEmptySubsequences: true)
    var commands = snapshot.commands.filter { $0.tokens.matches(terms) }
    if !isBlank, !commands.isEmpty {
      commands = LazySearchRanking.stableSorted(commands) { a, b in
        (a.row.disabled ? 0 : 1, a.row.priority?.rawValue ?? 0) > (b.row.disabled ? 0 : 1, b.row.priority?.rawValue ?? 0)
      }
      sections.append(section("Commands", commands.prefix(3).map { commandOption($0, section: "Commands") }))
    }

    if lowercased.isEmpty || "search all dew commands".contains(lowercased) || commands.count > 3 {
      sections.append(section("", [showAllCommandsOption()]))
    }

    // Settings with the typed words, right above Commands; and Dew Agent's Help on them, under Commands.
    let settings = model.settingRows
    if !settings.isEmpty {
      let index = sections.firstIndex { $0.title == "Commands" } ?? sections.count
      sections.insert(section("Settings", settings.map(settingOption)), at: index)
      if model.canAskDew {
        let after = (sections.firstIndex { $0.title == "Commands" } ?? index) + 1
        sections.insert(section("Help", [LazySearchOption(
          id: "Help|ask", action: .askHelp, title: "Ask Dew's Help about “\(text.trimmingCharacters(in: .whitespaces))”",
          icon: .custom("dew.sparkle.filled"), iconTint: .dewAgent)]), at: min(after, sections.count))
      }
    }

    // An answer worked out on the Mac is exact: first, above the Ask Dew row too, but never above a Go-to row or a page
    // that's open (`promotedIndex`).
    if let answer = model.localAnswer {
      sections.insert(section("Answer", [LazySearchOption(
        id: "Answer|answer", action: .copyAnswer(answer.copyText), title: answer.value, subtitle: "– \(answer.question)",
        icon: .symbol("equal"))]), at: Self.promotedIndex(sections.filter { $0.title != "Dew Agent" }))
    }

    if lowercased.isEmpty, !walkthroughPages, let media = activeMediaSection() { sections.append(media) }

    let reports = matchingReports(LazySearchRanking.topHitTerms(text))
    if !reports.isEmpty { sections.append(section("Your reports", reports)) }


    let workspaces = matchingWorkspaces()
    if !workspaces.isEmpty, !walkthroughPages {
      sections.append(section("Workspaces", workspaces.map { workspaceOption($0, section: "Workspaces") }))
    }

    let folders = matchingFolders()
    if !folders.isEmpty, !walkthroughPages {
      sections.append(section("Folders", folders.map { folderOption($0, section: "Folders") }))
    }

    if isBlank, !walkthroughPages {
      let others = snapshot.visibleWorkspaces.filter { $0.id != snapshot.currentWorkspaceID && $0.lastAccessed != nil }
      if !others.isEmpty {
        let recent = others.sorted { $0.lastAccessed! > $1.lastAccessed! }.prefix(3)
        sections.append(section("Recent Workspaces", recent.map { workspace in
          var option = workspaceOption(workspace, section: "Recent Workspaces")
          option.subtitle = "– \(workspace.lastAccessed.map { RelativeTime.full($0, now: model.env.now()) } ?? "recent")"
          return option
        }))
      }
      let visibleIDs = Set(snapshot.visibleWorkspaces.map(\.id))
      let recentTabs = (snapshot.tabs.filter { $0.workspaceID.map(visibleIDs.contains) ?? false } + snapshot.recentlyClosedTabs)
        .filter { $0.id != snapshot.primaryTabID && $0.id != snapshot.secondaryTabID && $0.lastAccessed != nil }
      if !recentTabs.isEmpty {
        let recent = recentTabs.sorted { $0.lastAccessed! > $1.lastAccessed! }.prefix(3)
        sections.append(section("Recent Pages", recent.map { recentPageOption($0) }))
      }
    }
    return sections
  }

  /// The sections that list pages the text found by name or words: a page read before goes under them.
  static let findsPages: Set<String> = ["Top Hits", "From pages you read"]

  /// Where a row moved up goes: first, but after a Go-to row and after Top
  /// Hits that list a page that's open. An answer, Dew Agent, a setting or a command never goes above the
  /// address typed or a page the person has open.
  static func promotedIndex(_ sections: [LazySearchSection]) -> Int {
    var index = 0
    for (i, section) in sections.enumerated() {
      if section.title == "Go to" || (section.title == "Top Hits" && section.options.contains(where: isOpenPage)) {
        index = i + 1
      }
    }
    return index
  }

  /// A row of a page that's open (not one pending deletion or recently closed).
  static func isOpenPage(_ option: LazySearchOption) -> Bool {
    switch option.action {
    case .historyItem(_, let tabID, let pending): return tabID != nil && !pending
    case .tab(_, let pending): return !pending
    default: return false
    }
  }

  /// The words that ask for reports by title ("report sync", "dew sync"): without one, an everyday word like "sync" lists
  /// no reports. Dropped before titles are matched.
  static let reportWords: Set<Substring> = ["report", "reports", "bug", "bugs", "dew"]

  /// A typed code's name as the server reads it (`normalizeCode`): "DEW", "DEW-" or "DEW "
  /// dropped only in front (D, E and W are code characters too: DEW-DEWX), I and L read as 1, O as 0. "7K2M".
  static func codeName(_ text: String, dropsDew: Bool = true) -> String {
    var body = Substring(text.uppercased())
    if dropsDew, body.hasPrefix("DEW") {
      body = body.dropFirst(3)
      if let next = body.first, next == "-" || next.isWhitespace { body = body.dropFirst() }
    }
    return String(body).replacingOccurrences(of: "I", with: "1").replacingOccurrences(of: "L", with: "1")
      .replacingOccurrences(of: "O", with: "0")
  }

  /// The person's reports, three at most: the one whose code is typed ("DEW-7K2M", "dew 7k2m", "7K2M", "DEW-7K2O" for
  /// 7K20; "DEW-12" from before codes) first, then, newest first, when the text says "report", "bug" or "dew", those
  /// whose title has every other typed word ("report sync"). "dew" or "report" alone lists none.
  /// "DEW-7K2M Sync stops after the Mac sleeps – Fixed in 0.0.41".
  func matchingReports(_ terms: [Substring]) -> [LazySearchOption] {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    guard trimmed.count >= 2, !terms.isEmpty else { return [] }
    let words = terms.filter { !Self.reportWords.contains($0) }
    let asksReports = words.count < terms.count
    // A typed code: the whole text, or with "report", "bug" or "dew" around it ("report DEW-7K2M", "7K2M bug"), each
    // word of what's left too. Read as the server reads one (`normalizeCode`).
    var typed = [Self.codeName(trimmed)]
    if asksReports {
      let rest = trimmed.split(whereSeparator: \.isWhitespace)
        .filter { !Self.reportWords.contains(Substring($0.lowercased())) }
      typed.append(Self.codeName(rest.joined(separator: " ")))
      typed += words.map { Self.codeName(String($0), dropsDew: false) }
    }
    let codes = Set(typed.filter { $0.count >= 2 })
    let byCode = codes.isEmpty ? [] : snapshot.reports.filter { codes.contains($0.codeName) }
    // The newest three title matches, kept in one pass: "report s" matches nearly every report, and sorting them all
    // was most of a keystroke's cost with 500 (LazySearchReportsTimingTests).
    var byTitle: [LazySearchSnapshot.ReportSummary] = []
    if asksReports, !words.isEmpty {
      let found = Set(byCode.map(\.code))
      for report in snapshot.reports where !found.contains(report.code) && report.tokens.matches(words) {
        let at = byTitle.firstIndex { $0.createdAt < report.createdAt } ?? byTitle.count
        guard at < 3 else { continue }
        byTitle.insert(report, at: at)
        if byTitle.count > 3 { byTitle.removeLast() }
      }
    }
    return (byCode + byTitle).prefix(3).map { report in
      LazySearchOption(id: "Your reports|\(report.code)", action: .report(report.code), title: "\(report.code) \(report.title)",
                       subtitle: "– \(report.status)", icon: .symbol(report.isIdea ? "lightbulb" : "exclamationmark.bubble"))
    }
  }

  private func section(_ title: String, _ options: [LazySearchOption]) -> LazySearchSection {
    LazySearchSection(title: title, options: options)
  }

  /// "Go to" text: a known domain offered inline, a website, or a local path ending in "/".
  private func goToText() -> String? {
    if let suggestion = model.currentAutocompleteSuggestion, snapshot.domainSet.contains(suggestion) { return suggestion }
    if URL.isWebsite(text) || URL.isLocalPath(text) { return text }
    return nil
  }

  private func goToSection(_ urlString: String) -> LazySearchSection {
    let websiteURL = urlString.components(separatedBy: "://").count == 1 ? "https://\(urlString)" : urlString
    let url = URL(string: websiteURL)
    // In private browsing the typed site isn't sent to Google's favicon service.
    let icon: IconSpec = model.isPrivate ? .symbol("globe") : url.map { .favicon(page: $0, fallback: "globe") } ?? .symbol("globe")
    return section("Go to", [LazySearchOption(id: "Go to|\(urlString)", action: .goTo(urlString), title: urlString, icon: icon, url: url)])
  }

  private func searchSection() -> LazySearchSection {
    let engine = snapshot.searchEngine
    let icon: IconSpec
    if case .custom = engine { icon = .symbol("magnifyingglass") } else { icon = engine.icon }
    // (While the Search row is highlighted the model swaps in the inline suggestion — `LazySearchModel.recompute`.)
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var options = [LazySearchOption(
      id: "Search|query", action: .search(query: query), title: query.isEmpty ? "Start typing" : query,
      subtitle: "– on \(engine.name)", icon: icon, disabled: query.isEmpty)]
    // No extension omnibox in private browsing: the extension would get what's typed.
    if model.omniboxExtension == nil, !model.isPrivate {
      for ext in snapshot.extensions where ext.omniboxKeyword != nil {
        options.append(LazySearchOption(
          id: "Search|omnibox:\(ext.id)", action: .optionFilter(.omnibox(extensionID: ext.id, name: ext.name)), title: query,
          subtitle: "– on \(ext.name)", icon: ext.iconURL.map { .image($0, fallback: "magnifyingglass") } ?? .symbol("magnifyingglass")))
      }
    }
    return section("Search", options)
  }

  private func omniboxSection() -> LazySearchSection? {
    guard let ext = model.omniboxExtension else { return nil }
    let icon: IconSpec = ext.iconURL.map { .image($0, fallback: "magnifyingglass") } ?? .symbol("magnifyingglass")
    let result = model.omniboxResult
    var options: [LazySearchOption] = result.suggestions.enumerated().map { index, suggestion in
      var title = suggestion.content
      var subtitle: String?
      if ext.name == "Bookface" {
        let components = suggestion.description.strip(prefix: "(").split(separator: ")", maxSplits: 1)
        if components.count == 2 {
          title = String(components[1]).trimmingCharacters(in: .whitespaces)
          subtitle = "– " + String(components[0])
        }
      }
      return LazySearchOption(id: "\(ext.name)|\(index)", action: .omnibox(extensionID: ext.id, name: ext.name, text: suggestion.content),
                              title: title, subtitle: subtitle, icon: icon)
    }
    if let description = result.defaultDescription {
      options.insert(LazySearchOption(id: "\(ext.name)|default", action: .omnibox(extensionID: ext.id, name: ext.name, text: text),
                                      title: description, icon: icon), at: 0)
    }
    if options.count > 4, !model.showAllOmniboxResults {
      options = Array(options.prefix(4))
      options.append(LazySearchOption(id: "\(ext.name)|showAll", action: .optionFilter(.omnibox(extensionID: ext.id, name: ext.name)),
                                      title: "Show all results", icon: .symbol("ellipsis"), style: .command))
    }
    return section(ext.name, options)
  }

  // MARK: Top hits

  private func topHits(isBlank: Bool) -> (title: String, hits: [LazySearchSnapshot.TopHit]) {
    let historyText = text.lowercased().trimmingCharacters(in: .whitespaces)

    var hits: [LazySearchSnapshot.TopHit]
    if historyText.isEmpty {
      hits = snapshot.history.prefix(3).map { LazySearchSnapshot.TopHit(entry: $0, tab: nil, title: $0.displayTitle, url: $0.url) }
    } else {
      let terms = LazySearchRanking.topHitTerms(text)
      let tabs = snapshot.tabCandidates
      let saved: [LazySearchRanking.SearchCandidate] = []
      let history = snapshot.historyCandidates
      let ranked = Self.rankCandidates(tabs: tabs, saved: saved, history: history, searchTerms: terms)
      hits = ranked.compactMap { snapshot.topHit(forKey: $0.key) }
    }
    hits = Self.oneRowPerDestination(hits)

    if isBlank, let workspaceHits = workspaceTopHits().map(Self.oneRowPerDestination), workspaceHits.count > 1 {
      hits = Array(workspaceHits.prefix(3))
    }
    return ("Top Hits", Array(hits.prefix(3)))
  }

  /// One row per destination, best first: several history items (URL variants, redirects) can resolve to the same open
  /// tab, whose row is keyed by that tab, so the tab was listed up to three times sharing one selection highlight.
  /// One row per tab is kept deliberately.
  static func oneRowPerDestination(_ hits: [LazySearchSnapshot.TopHit]) -> [LazySearchSnapshot.TopHit] {
    var seen = Set<String>()
    return hits.filter { seen.insert($0.tab.map { "tab:\($0.id.uuidString)" } ?? $0.url.absoluteString).inserted }
  }

  /// Top-hit ranking: open pages first (saved, custom title, score, current workspace), 3 or more and it's done; then
  /// saved pages by score, 3 or more and it's done; then history in order, skipping titles already listed, until 3.
  static func rankCandidates(tabs: [LazySearchRanking.SearchCandidate], saved: [LazySearchRanking.SearchCandidate],
                             history: [LazySearchRanking.SearchCandidate], searchTerms: [Substring]) -> [LazySearchRanking.SearchCandidate] {
    func matches(_ candidate: LazySearchRanking.SearchCandidate) -> Bool {
      guard !searchTerms.isEmpty else { return true }
      return candidate.titleTokens.matches(searchTerms) || candidate.hostTokens.matches(searchTerms)
    }
    func score(_ c: LazySearchRanking.SearchCandidate) -> (Int, Int, Double, Int) {
      (c.isSaved ? 1 : 0, c.hasOverriddenTitle ? 1 : 0, c.visitCountScore, c.isInCurrentWorkspace ? 1 : 0)
    }
    let tabResults = LazySearchRanking.stableSorted(tabs.filter(matches)) { score($0) > score($1) }
    if tabResults.count >= 3 { return tabResults }
    var results = tabResults + LazySearchRanking.stableSorted(saved.filter(matches)) { $0.visitCountScore > $1.visitCountScore }
    if results.count >= 3 { return results }
    var titles = Set(results.map(\.title))
    for candidate in history {
      guard matches(candidate), !titles.contains(candidate.title) else { continue }
      results.append(candidate)
      titles.insert(candidate.title)
      if results.count >= 3 { return results }
    }
    return results
  }

  /// Current workspace's top hits (its visits grouped per item, by summed score) with the item's latest tab.
  private func workspaceTopHits() -> [LazySearchSnapshot.TopHit]? {
    guard snapshot.currentWorkspace != nil else { return nil }
    return snapshot.currentWorkspaceTopHits.map { entry in
      let tab = snapshot.linkedTab(of: entry)
      return LazySearchSnapshot.TopHit(entry: entry, tab: tab, title: LazySearchSnapshot.title(tab: tab, entry: entry), url: entry.url)
    }
  }

  private func topHitOption(_ hit: LazySearchSnapshot.TopHit, section: String) -> LazySearchOption {
    var subtitle = ""
    var subtitleIcon: IconSpec?
    let tab = hit.tab
    let pending = tab.map { $0.isPendingDeletion || snapshot.pendingTabIDs.contains($0.id) } ?? false
    if let tab {
      if let timeDeleted = tab.timeDeleted {
        subtitle = "– done \(RelativeTime.full(timeDeleted, now: model.env.now())) "
      } else if let workspace = tab.workspaceID.flatMap({ snapshot.workspaceByID[$0] }) {
        if workspace.id == snapshot.currentWorkspaceID {
          subtitle = "– already open here"
        } else {
          subtitle = "– already open in \(workspace.title)"
          subtitleIcon = workspace.iconSpec
        }
      }
      if tab.isPlayingAudio { subtitleIcon = .symbol(tab.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") }
    }
    return LazySearchOption(
      id: "\(section)|\(tab.map { "tab:\($0.id.uuidString)" } ?? hit.url.absoluteString)",
      action: .historyItem(url: hit.url, openTabID: tab?.id, pendingDeletion: pending),
      secondaryAction: tab != nil ? .duplicate : nil, title: hit.title, subtitle: subtitle, subtitleIcon: subtitleIcon,
      icon: Self.pageIcon(favicon: tab?.faviconURL ?? hit.entry?.faviconURL, page: hit.url, isPrivate: tab?.isPrivate == true),
      url: hit.url)
  }

  // MARK: Rows

  /// A private page's icon is its own favicon or the globe: its site isn't sent to Google's favicon service.
  nonisolated static func pageIcon(favicon: URL?, page: URL?, isPrivate: Bool = false) -> IconSpec {
    if let favicon { return .image(favicon, fallback: "globe") }
    if !isPrivate, let page, page.host != nil { return .favicon(page: page, fallback: "globe") }
    return .symbol("globe")
  }

  private func matchingWorkspaces() -> [WorkspaceSummary] {
    let query = text.lowercased()
    let visible = snapshot.visibleWorkspaces
    if query.isEmpty { return Array(visible.prefix(3)) }
    return Array(visible.filter { $0.title.lowercased().contains(query) }.prefix(3))
  }

  /// Folders whose name has every typed word (only while typing), the current workspace's first; at most 3.
  private func matchingFolders() -> [FolderSummary] {
    let terms = text.lowercased().split(separator: " ", omittingEmptySubsequences: true)
    guard !terms.isEmpty else { return [] }
    let matching = snapshot.folders.filter { folder in
      let name = folder.name.lowercased()
      return terms.allSatisfy { name.contains($0) }
    }
    let here = matching.filter { $0.workspaceID == snapshot.currentWorkspaceID }
    return Array((here + matching.filter { $0.workspaceID != snapshot.currentWorkspaceID }).prefix(3))
  }

  private func folderOption(_ folder: FolderSummary, section: String) -> LazySearchOption {
    let pages = "\(folder.pageCount) page".pluralize(count: folder.pageCount)
    let place = folder.workspaceID == snapshot.currentWorkspaceID ? "" : snapshot.workspaceByID[folder.workspaceID].map { " in \($0.title)" } ?? ""
    return LazySearchOption(
      id: "\(section)|folder:\(folder.id.uuidString)", action: .folder(folder.id), title: folder.name,
      subtitle: "– \(pages)\(place)", icon: .symbol(folder.icon ?? "folder"))
  }

  private func workspaceOption(_ workspace: WorkspaceSummary, section: String) -> LazySearchOption {
    let count = workspace.tabCount
    return LazySearchOption(
      id: "\(section)|ws:\(workspace.id.uuidString)", action: .workspace(workspace.id), title: workspace.title,
      subtitle: "– \(count > 0 ? "\(count) open" : "Zero") page".pluralize(count: count), icon: workspace.iconSpec)
  }

  /// ⌥⌘N's bar only (the main window shows the applets' tiles): up to 3 of the current workspace's applets matching
  /// what's typed, by name or site.
  private func matchingApplets() -> [TabSummary] {
    let query = text.lowercased().trimmingCharacters(in: .whitespaces)
    guard model.opensInMiniWindow, !query.isEmpty else { return [] }
    return Array(snapshot.applets.filter { applet in
      applet.rowTitle.lowercased().contains(query) || (applet.url?.host()?.lowercased().contains(query) ?? false)
    }.prefix(3))
  }

  private func appletOption(_ applet: TabSummary) -> LazySearchOption {
    LazySearchOption(
      id: "Applets|applet:\(applet.id.uuidString)", action: .applet(applet.id), title: applet.rowTitle, subtitle: "– Applet",
      icon: Self.pageIcon(favicon: applet.faviconURL, page: applet.url, isPrivate: applet.isPrivate), url: applet.url)
  }

  private func activeMediaSection() -> LazySearchSection? {
    let visibleIDs = Set(snapshot.visibleWorkspaces.map(\.id))
    let playing = snapshot.tabs.filter { $0.isPlayingAudio && ($0.workspaceID.map(visibleIDs.contains) ?? false) }
    guard !playing.isEmpty,
          let mute = snapshot.commands.first(where: { $0.row.title == "Mute all pages currently playing audio" }) else { return nil }
    var options = playing.map { tab in
      LazySearchOption(
        id: "Active Media|tab:\(tab.id.uuidString)", action: .tab(id: tab.id, pendingDeletion: tab.isPendingDeletion), secondaryAction: .duplicate,
        title: tab.rowTitle, subtitle: tab.isAudioMuted ? "– muted" : "– currently playing",
        subtitleIcon: .symbol(tab.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"),
        icon: Self.pageIcon(favicon: tab.faviconURL, page: tab.url, isPrivate: tab.isPrivate), url: tab.url)
    }
    if playing.contains(where: { !$0.isAudioMuted }) { options.append(commandOption(mute, section: "Active Media")) }
    return section("Active Media", options)
  }

  private func recentPageOption(_ tab: TabSummary) -> LazySearchOption {
    let now = model.env.now()
    let subtitle: String
    var subtitleIcon: IconSpec?
    let pending = tab.isPendingDeletion || snapshot.pendingTabIDs.contains(tab.id)
    if let timeDeleted = tab.timeDeleted {
      subtitle = "– done \(RelativeTime.full(timeDeleted, now: now)) "
    } else {
      var workspacePart = ""
      if !pending {
        let workspace = tab.workspaceID.flatMap { snapshot.workspaceByID[$0] }
        workspacePart = "in \(workspace?.title ?? "")"
        subtitleIcon = workspace?.iconSpec
      }
      subtitle = "– \(tab.lastAccessed.map { RelativeTime.full($0, now: now) } ?? "recently") \(workspacePart)"
    }
    return LazySearchOption(
      id: "Recent Pages|tab:\(tab.id.uuidString)", action: .tab(id: tab.id, pendingDeletion: pending), secondaryAction: .duplicate,
      title: tab.rowTitle, subtitle: subtitle, subtitleIcon: subtitleIcon,
      icon: Self.pageIcon(favicon: tab.faviconURL, page: tab.url, isPrivate: tab.isPrivate),
      url: tab.url)
  }

  private func commandOption(_ command: LazySearchSnapshot.CommandRowSnapshot, section: String) -> LazySearchOption {
    let row = command.row
    return LazySearchOption(
      id: "\(section)|cmd:\(command.id.rawValue)", action: .command(command.id), title: row.title, subtitle: row.subtitle,
      subtitleIcon: row.subtitleIcon, icon: row.icon, disabled: row.disabled, keycaps: command.keycaps.isEmpty ? nil : command.keycaps,
      style: .command, newFeature: row.newFeature, shiftOption: row.shiftOption, category: row.category, priority: row.priority,
      rightText: row.rightText)
  }

  /// A setting and its value now; its verb says what ⏎ does. When the text isn't what the person typed (another agent's,
  /// or what the bar opened with), the row only opens Settings there: a setting is the person's to change.
  private func settingOption(_ row: LazySearchSettings.Row) -> LazySearchOption {
    let mayChange = !model.textNotTypedByPerson
    return LazySearchOption(id: "Settings|\(row.key)", action: .setting(key: row.key, value: mayChange ? row.target : nil,
                                                                     verb: mayChange ? row.verb : "Open"), title: row.title,
                     subtitle: "– \(row.shown)", icon: .symbol(row.key == "theme" ? "circle.lefthalf.filled" : "slider.horizontal.3"))
  }

  /// Old `CommandLine.showMoreCommand`.
  private func showAllCommandsOption() -> LazySearchOption {
    LazySearchOption(id: "|showAllCommands", action: .optionFilter(.command), title: "Search all Dew Commands", icon: .symbol("ellipsis"),
                     keycaps: snapshot.commandLineKeycaps.isEmpty ? nil : snapshot.commandLineKeycaps, style: .command)
  }

  // MARK: - Filters

  /// First rows of the empty Command Line (⌘K), in this order.
  static let pinnedPaletteCommands: [CommandID] = [.toggleCheatSheet, .openFeedbackForm]

  private func paletteSections(_ filter: LazySearchFilter) -> [LazySearchSection] {
    let lowercased = text.lowercased()
    let terms = lowercased.split(separator: " ", omittingEmptySubsequences: true)
    var matched = lowercased.isEmpty ? snapshot.commands : snapshot.commands.filter { $0.tokens.matches(terms) }
    if case .commandCategory(let category) = filter { matched = matched.filter { $0.row.category == category } }
    if openInSide { matched = matched.filter(\.row.shiftOption) }

    var sections: [LazySearchSection] = []
    if filter == .command, lowercased.isEmpty, !openInSide {
      // The cheat sheet and feedback commands: the Command Line (the top bar's ⌘) opens on them.
      let pinned = Self.pinnedPaletteCommands.compactMap { id in snapshot.commands.first { $0.id == id } }
      if !pinned.isEmpty { sections.append(section("", pinned.map { commandOption($0, section: "") })) }
    }
    if filter == .command {
      let newFeatures = snapshot.commands.filter { $0.row.newFeature && (lowercased.isEmpty || $0.titleTokens.matches(terms)) }
      if !newFeatures.isEmpty {
        sections.append(section("New Features", newFeatures.filter { !openInSide || $0.row.shiftOption }
          .map { commandOption($0, section: "New Features") }))
      }
    }
    for category in CommandCategory.allCases {
      let title = category.sectionTitle
      let commands = matched.filter { $0.row.category == category }
      if model.expandedCategories.contains(category) || filter == .commandCategory(category) {
        sections.append(section(title, commands.map { commandOption($0, section: title) }))
      } else if !commands.isEmpty {
        var options = commands.prefix(commands.count < 5 ? commands.count : 4).map { commandOption($0, section: title) }
        if commands.count >= 5 {
          options.append(LazySearchOption(id: "\(title)|showMore", action: .optionFilter(.commandCategory(category)), title: "Show more",
                                          icon: .symbol("ellipsis"), style: .command, category: category))
        }
        sections.append(section(title, options))
      }
    }
    return sections
  }

  private func newDocsSections() -> [LazySearchSection] {
    let lowercased = text.lowercased()
    let terms = lowercased.split(separator: " ", omittingEmptySubsequences: true)
    let matched = snapshot.commands.filter {
      $0.row.category == .webAppActions && (lowercased.isEmpty || $0.tokens.matches(terms)) && $0.row.shiftOption == openInSide
    }
    var byCategory: [QuickCreateCommand.Category: [LazySearchSnapshot.CommandRowSnapshot]] = [:]
    for command in matched {
      let category = QuickCreateCommand.allCases.first { $0.commandTitle == command.row.title }?.category ?? .dew
      byCategory[category, default: []].append(command)
    }
    return QuickCreateCommand.Category.allCases.compactMap { category in
      guard let commands = byCategory[category], !commands.isEmpty else { return nil }
      return section(category.title, commands.map { commandOption($0, section: category.title) })
    }
  }

  private func historySections() -> [LazySearchSection] {
    let (groups, allFound, folded) = LazySearchRanking.groupHistoryVisits(model.visitInputList, matching: text, max: model.maxHistoryOptions)
    model.setHistoryAllFound(allFound)
    let visits = model.visitList
    model.setFoldedHistoryURLs(Dictionary(folded.map { (visits[$0.key].url, $0.value) }, uniquingKeysWith: +))
    var sections = groups.map { day, inputs in
      let title = RelativeTime.historyDay(day)
      return section(title, inputs.map { input in
        let visit = visits[input.payload]
        let site = Self.historySite(visit.url)
        return LazySearchOption(
          // By address, not list position: a removed row's neighbours keep their identity and glide up.
          id: "\(title)|\(visit.url.absoluteString)", action: .historyVisit(url: visit.url), title: visit.title.isEmpty ? site : visit.title,
          subtitle: site, icon: Self.pageIcon(favicon: visit.faviconURL, page: visit.url), url: visit.url,
          style: .history, rightText: RelativeTime.historyTime(visit.visitDate))
      })
    }
    guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return sections }
    if model.keepsPageText {
      // Hindsight: pages whose words match, under the ones found by title or address (once each).
      let shown = Set(groups.flatMap { $0.1.map { visits[$0.payload].url } })
      let rows = model.keptHits.filter { !shown.contains($0.url) }.map { hit in
        let site = Self.historySite(hit.url)
        return LazySearchOption(id: LazySearchModel.keptRowIDPrefix + hit.url.absoluteString, action: .historyVisit(url: hit.url), title: hit.title.isEmpty ? site : hit.title,
                                subtitle: hit.snippet.isEmpty ? site : hit.snippet, icon: Self.pageIcon(favicon: nil, page: hit.url),
                                url: hit.url, style: .history, rightText: RelativeTime.full(hit.capturedAt), fromHindsight: true)
      }
      if !rows.isEmpty { sections.append(section(LazySearchModel.keptSectionTitle, rows)) }
    } else if groups.isEmpty, model.hasHindsight {
      sections.append(section("", [LazySearchOption(
        id: "hindsight|setUp", action: .setUpHindsight, title: "Search page text",
        subtitle: "Hindsight finds pages you've read by what they said. Turn it on in Settings.", icon: .symbol("text.magnifyingglass"))]))
    }
    return sections
  }


  /// "From pages you read": what Hindsight kept whose words match, under Top Hits, a page Top Hits lists left out.
  /// Pages with every word come first, then pages with some.
  private func readSection(shown: Set<URL>) -> LazySearchSection? {
    guard model.filterValue == nil, model.keepsPageText, model.keptSearchLimit != nil else { return nil }
    let rows = model.keptHits.filter { !shown.contains($0.url) }.prefix(LazySearchModel.readLimit).map { hit in
      let site = Self.historySite(hit.url)
      return LazySearchOption(
        id: "\(LazySearchModel.readSectionTitle)|\(hit.url.absoluteString)", action: .historyVisit(url: hit.url),
        title: hit.title.isEmpty ? site : hit.title, subtitle: site, icon: Self.pageIcon(favicon: nil, page: hit.url, isPrivate: model.isPrivate),
        url: hit.url, style: .passage, rightText: RelativeTime.full(hit.capturedAt, now: model.env.now()), passage: hit.snippet,
        fromHindsight: true)
    }
    return rows.isEmpty ? nil : section(LazySearchModel.readSectionTitle, Array(rows))
  }

  /// The site after a History row's title: the host without "www." (a file's name for a file).
  static func historySite(_ url: URL) -> String {
    guard let host = url.host(), !host.isEmpty else { return url.isFileURL ? url.lastPathComponent : url.absoluteString }
    return host.strip(prefix: "www.")
  }

  private func rewordSections() -> [LazySearchSection] {
    let secondary = openInSide
    let tab = secondary ? snapshot.secondaryTabID.flatMap { snapshot.tabByID[$0] } : snapshot.primaryTabID.flatMap { snapshot.tabByID[$0] }
    let tabTitle = tab.map { $0.overriddenTitle ?? $0.title }
    func row(_ section: String, _ prompt: String, title: String? = nil, subtitle: String? = nil, icon: IconSpec? = nil) -> LazySearchOption {
      LazySearchOption(
        id: "\(section)|\(title ?? "prompt")", action: .reword(prompt: prompt, inSide: secondary), title: title ?? "Reword this webpage: \(prompt)",
        subtitle: subtitle, icon: icon ?? .custom("dew.sparkle.filled"), iconTint: .dewAgent, disabled: prompt.isEmpty, newFeature: true)
    }
    return [
      section("Reword", [
        row("Reword", text, title: text.isEmpty ? "Start typing" : nil,
            subtitle: text.isEmpty ? nil : "– this will edit the content of \(tabTitle ?? "this webpage")"),
        row("Reword", "shorter and simpler", title: "Make it simpler", icon: .symbol("👌")),
      ]),
      section("Translate", [
        row("Translate", "in English", title: "Translate this page to English", icon: .symbol("🇬🇧")),
        row("Translate", "in French", title: "Translate this page to French", icon: .symbol("🇫🇷")),
        row("Translate", "in Spanish", title: "Translate this page to Spanish", icon: .symbol("🇪🇸")),
        row("Translate", "in Hindi", title: "Translate this page to Hindi", icon: .symbol("🇮🇳")),
      ]),
    ]
  }
}
