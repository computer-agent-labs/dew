import Foundation
import Observation

/// The command bar's model: text, filter, locked modifiers, sections and execution.
///
/// Options are rebuilt synchronously on every change from a `LazySearchSnapshot` captured when the bar opens (the old
/// model re-fetched Core Data on a private queue behind a debounce). Choosing re-runs the builder first, so typing
/// ahead of a render still resolves to the right row.
@MainActor
@Observable
public final class LazySearchModel {
  public static let defaultPlaceholder = "Search or ask a question…"
  /// In private browsing, where Dew Agent is off (2026-10-12).
  public static let privatePlaceholder = "Search or type an address"
  public static let historyPageSize = 100

  @ObservationIgnored public let env: CommandEnvironment
  @ObservationIgnored private let suggestionsClient: any SearchSuggestionsFetching
  /// Delay before asking for search suggestions (a newer keystroke cancels the request).
  @ObservationIgnored public var suggestionsDebounce: TimeInterval = 0.08
  @ObservationIgnored public private(set) var snapshot: LazySearchSnapshot
  @ObservationIgnored private var visits: [HistoryVisitEntry]?
  @ObservationIgnored private var visitInputs: [LazySearchRanking.HistoryVisitInput] = []
  @ObservationIgnored private var suggestionsTask: Task<Void, Never>?
  @ObservationIgnored private var omniboxTask: Task<Void, Never>?
  /// Builder runs (tests / perf).
  @ObservationIgnored public private(set) var computeCount = 0

  public let createLastTab: Bool
  /// The request came from a private page (`LazySearchRequest.isPrivate`).
  @ObservationIgnored private let requestIsPrivate: Bool
  /// The page whose URL the bar edits and its workspace (`LazySearchRequest.tabID` / `workspaceID`): Replace navigates
  /// that page and the pages the bar opens go into that workspace, even while the main window shows another one.
  @ObservationIgnored private let targetTabID: UUID?
  @ObservationIgnored private let targetWorkspaceID: UUID?
  /// ⌥⌘N's bar: the addresses it opens go into a mini-window (`LazySearchRequest.opensInMiniWindow`).
  @ObservationIgnored public let opensInMiniWindow: Bool
  public private(set) var text: String
  public private(set) var filterValue: LazySearchFilter?
  public private(set) var omniboxExtension: ExtensionSummary?
  public var lockedModifiers: LazySearchModifiers
  public var highlightedIndex = 0
  public private(set) var sections: [LazySearchSection] = []
  public private(set) var flatOptions: [LazySearchOption] = []
  @ObservationIgnored private var flatSectionTitles: [String] = []
  public private(set) var expandedCategories: [CommandCategory] = []
  public private(set) var maxHistoryOptions = LazySearchModel.historyPageSize
  public private(set) var allMatchingHistoryFound = true
  /// Inline completion currently offered by the text field (typed prefix + remainder), reported by the field.
  public private(set) var currentAutocompleteSuggestion: String?
  public private(set) var searchSuggestions: [String] = []
  public private(set) var omniboxResult = OmniboxResult()
  public private(set) var showAllOmniboxResults = false
  /// The secondary-action pill is hovered.
  public var manualUseSecondaryAction = false
  /// Set once an option ran; the field stops accepting edits.
  public private(set) var disabled = false

  public init(env: CommandEnvironment, request: LazySearchRequest = LazySearchRequest(),
              suggestionsClient: any SearchSuggestionsFetching = NoSuggestionsClient(), snapshot: LazySearchSnapshot? = nil) {
    self.env = env
    self.suggestionsClient = suggestionsClient
    self.snapshot = snapshot ?? LazySearchSnapshot.capture(env)
    self.text = request.text ?? ""
    self.filterValue = request.filter
    self.lockedModifiers = request.modifiers ?? []
    self.createLastTab = request.createLastTab
    self.requestIsPrivate = request.isPrivate
    self.targetTabID = request.tabID
    self.targetWorkspaceID = request.workspaceID
    self.opensInMiniWindow = request.opensInMiniWindow
    if filterValue == .history { loadVisits() }
    recompute()
    scheduleSuggestions()
  }

  // MARK: - Inputs

  public var searchText: String {
    get { text }
    set { setSearchText(newValue) }
  }

  public var filter: LazySearchFilter? {
    get { filterValue }
    set {
      guard newValue != filterValue else { return }
      filterValue = newValue
      if newValue == .history { loadVisits() }
      recompute()
    }
  }

  private func setSearchText(_ newValue: String) {
    guard newValue != text else { return }
    text = newValue
    if maxHistoryOptions != Self.historyPageSize { maxHistoryOptions = Self.historyPageSize }
    highlightedIndex = 0
    showAllOmniboxResults = false
    // "{keyword} " switches into that extension's omnibox (not in private browsing: the extension would get the text).
    if omniboxExtension == nil, !isPrivate,
       let ext = snapshot.extensions.first(where: { $0.omniboxKeyword.map { newValue == "\($0) " } ?? false }) {
      setOmniboxExtension(ext)
      text = ""
    }
    recompute()
    scheduleSuggestions()
    requestOmniboxSuggestions()
  }

  public func setAutocompleteSuggestion(_ suggestion: String?) {
    guard suggestion != currentAutocompleteSuggestion else { return }
    currentAutocompleteSuggestion = suggestion
    recompute()
  }

  public func setOmniboxExtension(_ ext: ExtensionSummary?) {
    guard ext?.id != omniboxExtension?.id else { return }
    omniboxExtension = ext
    omniboxResult = OmniboxResult()
    recompute()
  }

  /// Chip click or double-tap / long-press of a modifier.
  public func toggleLock(_ modifier: LazySearchModifiers) {
    lockedModifiers = lockedModifiers.toggling(modifier, on: !lockedModifiers.contains(modifier))
  }

  /// Double-tap / long-press gesture (from `KeyboardModeState.modifierLockGestureCount`): toggles the lock of every
  /// pressed modifier.
  public func applyLockGesture(_ flags: ShortcutModifiers) {
    for modifier in LazySearchModifiers.allCases where LazySearchModifiers.pressed(flags).contains(modifier) {
      toggleLock(modifier)
    }
  }

  /// History filter "View more…".
  public func incrementHistoryOptions() {
    maxHistoryOptions += Self.historyPageSize
    recompute()
  }

  /// Re-reads the app state (e.g. after a tab finished loading while the bar is open).
  public func refreshSnapshot() {
    snapshot = LazySearchSnapshot.capture(env)
    visits = nil
    if filterValue == .history { loadVisits() }
    recompute()
  }

  // MARK: - Derived state

  /// Private browsing: a private workspace is current, or the bar edits a private page's URL. Nothing typed leaves the
  /// app then: no search suggestions, no extension omnibox, no Dew Agent, no icon requests (rows show only icons already on
  /// this Mac: `LazySearchView` asks `CommandImageCache` offline). Nothing typed is kept either: the bar records no
  /// typed text, searches or picks, and the pages it opens add no history (`TabRuntime.recordHistory`). The bar says so
  /// in its banner (2026-10-12).
  /// ⌥⌘N's bar opens into a link's normal workspace, whatever the main window shows: never private.
  public var isPrivate: Bool { !opensInMiniWindow && (requestIsPrivate || snapshot.isPrivateWorkspace) }

  /// Where what the bar opens goes is private: the edited page (`targetTabID`) is, else the current workspace is. A
  /// private page's address never goes into a normal page (it would be saved, synced and added to history there).
  private var opensIntoPrivate: Bool { !opensInMiniWindow && (targetTabID != nil ? requestIsPrivate : snapshot.isPrivateWorkspace) }

  /// Where what the bar opens goes: the edited page's workspace (a mini-window's, whatever the main window shows), else
  /// the current one. Every row's action follows it and its privacy (`opensIntoPrivate`), not the main window's.
  private var destinationWorkspaceID: UUID? { targetWorkspaceID ?? snapshot.currentWorkspaceID }

  /// The page Replace navigates: the edited one, else the current main or split-screen page.
  private func replacedTabID(side: Bool) -> UUID? {
    targetTabID ?? (side ? env.context.secondaryTabID : env.context.primaryTabID)
  }

  public var selectedOption: LazySearchOption? { flatOptions[safe: highlightedIndex] }
  public func sectionTitle(ofOptionAt index: Int) -> String { flatSectionTitles[safe: index] ?? "" }

  public var pressedModifiers: LazySearchModifiers { .pressed(env.keyboard.currentModifiers) }

  public func allowedModifiers(for option: LazySearchOption) -> LazySearchModifiers {
    let side = pressedModifiers.union(lockedModifiers).contains(.side)
    return option.allowedModifiers(hasTargetTab: targetTabID != nil || (side ? snapshot.secondaryTabID : snapshot.primaryTabID) != nil)
  }

  /// (held ∪ locked) ∩ allowed-for-the-highlighted-row.
  public var activeModifiers: LazySearchModifiers {
    let allowed = selectedOption.map(allowedModifiers(for:)) ?? .all
    return pressedModifiers.union(lockedModifiers).intersection(allowed)
  }

  public var openInSide: Bool { activeModifiers.contains(.side) }
  public var openHere: Bool { activeModifiers.contains(.here) }

  /// ⌘ held or the pill hovered.
  public var useSecondaryAction: Bool { env.keyboard.currentModifiers.contains(.command) || manualUseSecondaryAction }

  /// Inline-completion candidates: ranked domains, then Google suggestions (disabled under filters).
  public var autoCompleteSuggestions: [String] {
    filterValue?.hasSeparateStructure == true ? [] : snapshot.domains + searchSuggestions
  }

  public var placeholder: String {
    guard let placeholder = filterValue?.placeholder, !placeholder.isEmpty else {
      return isPrivate ? Self.privatePlaceholder : Self.defaultPlaceholder
    }
    return placeholder
  }

  /// Modifier chips shown right of the field.
  public var modifierChips: [LazySearchModifiers] {
    // ⌥⌘N's bar: what's picked always opens in a mini-window (no page to replace, no split screen).
    if opensInMiniWindow { return [] }
    switch filterValue {
    case .command, .commandCategory, .newDocs: return [.side]
    case .ai: return []
    default: return LazySearchModifiers.allCases
    }
  }

  /// Inline completion allowed only while a "Go to" row is highlighted.
  public var isGoToHighlighted: Bool {
    if case .goTo = selectedOption?.action { return true }
    return false
  }

  public func secondaryText(_ action: LazySearchSecondaryAction) -> String {
    "Duplicate"
  }

  public func secondaryShortDescription(_ action: LazySearchSecondaryAction) -> String {
    "duplicate"
  }

  public func secondaryIcon(_ action: LazySearchSecondaryAction) -> IconSpec {
    .symbol("doc.on.doc")
  }

  /// Header icon: the highlighted row's icon while typing (not for workspace rows; the ⌘ action's icon while ⌘ is
  /// held), else the filter's icon.
  public var headerIcon: IconSpec? {
    if let icon = filterValue?.icon { return icon }
    guard let option = selectedOption, !text.isEmpty else { return nil }
    switch option.action {
    case .workspace: return nil
    default:
      if useSecondaryAction, let secondary = option.secondaryAction { return secondaryIcon(secondary) }
      return option.icon
    }
  }

  /// Ghost text: typed text (or the inline suggestion) and the remainder completed from the
  /// highlighted row's URL (minus scheme/www) or title (cut at " – ", " - ", " | ").
  public var ghostText: (typed: String, completion: String) {
    let typed = currentAutocompleteSuggestion ?? text
    guard let option = selectedOption, !typed.isEmpty else { return (typed, "") }
    let lowered = Self.stripScheme(typed).lowercased()
    if let url = option.url?.absoluteString {
      let loweredURL = Self.stripScheme(url).lowercased()
      if loweredURL.hasPrefix(lowered) { return (typed, String(loweredURL.dropFirst(lowered.count))) }
    }
    var title = option.title
    for divider in [" – ", " - ", " | "] { title = title.components(separatedBy: divider)[0] }
    if title.lowercased().hasPrefix(lowered) { return (typed, String(title.dropFirst(typed.count))) }
    return (typed, "")
  }

  /// Host hint after the ghost text.
  public func ghostHint(fullText: String) -> String? {
    guard !text.isEmpty, let option = selectedOption else { return nil }
    if option.category != nil, option.title.lowercased() != fullText.lowercased() { return " – \(option.title)" }
    if URL.isWebsite(fullText) { return nil }
    if URL.isWebsite(text), let host = option.url?.host, host.contains(".") { return " - \(host)" }
    if let secondary = option.secondaryAction, useSecondaryAction { return " - \(secondaryText(secondary))" }
    let engine = snapshot.searchEngine
    if case .search = option.action { return " - \(engine.name) Search" }
    if let url = option.url, url.absoluteString.contains(engine.searchURLTemplate.replacingOccurrences(of: "[searchTerms]", with: "")) {
      return " - \(engine.name) Search"
    }
    if let host = option.url?.host, host.contains(".") { return " - \(host)" }
    return nil
  }

  /// Text after accepting the ghost completion (⇥ / →); URLs complete up to the next "/".
  public func acceptGhostCompletion() {
    let (typed, completion) = ghostText
    guard !completion.isEmpty else { return }
    let full = typed + completion
    if URL.isWebsite(full) {
      searchText = typed + completion.components(separatedBy: "/")[0] + "/"
    } else {
      searchText = full
    }
  }

  private static func stripScheme(_ string: String) -> String {
    string.strip(prefix: "http://").strip(prefix: "https://").strip(prefix: "www.")
  }

  // MARK: - Execution

  /// ⏎ / click: re-runs the builder for the current text, then performs the row at `min(index, count − 1)`.
  public func choose(at index: Int) {
    recompute()
    guard !flatOptions.isEmpty else { return }
    let index = min(index, flatOptions.count - 1)
    let option = flatOptions[index]
    guard !option.disabled else { return }
    perform(option, sectionTitle: flatSectionTitles[index], secondaryAction: useSecondaryAction ? option.secondaryAction : nil)
  }

  public func perform(_ option: LazySearchOption, sectionTitle: String = "", secondaryAction: LazySearchSecondaryAction? = nil) {
    let ctx = env.context
    let side = openInSide
    let here = openHere
    let duplicate = secondaryAction == .duplicate

    func finish() {
      disabled = true
      if env.modals.modal?.isLazySearch == true { env.modals.dismiss() }
    }

    switch option.action {
    case .historyVisit(let url):
      if opensInMiniWindow {
        ctx.openInMiniWindow(url)
      } else {
        ctx.createTab(url: url, options: TabOpenOptions(inSide: side, switchToTab: true, workspaceID: targetWorkspaceID, followsSiteRules: true))
      }
      finish()

    case let .historyItem(url, openTabID, _):
      if let tabID = openTabID, snapshot.tabByID[tabID] != nil {
        performTab(tabID, side: side, here: here, duplicate: duplicate)
      } else if let entry = snapshot.history.first(where: { $0.url == url }), let tab = snapshot.linkedTab(of: entry) {
        performTab(tab.id, side: side, here: here, duplicate: duplicate)
      } else if opensInMiniWindow {
        ctx.openInMiniWindow(url)
      } else if here && !duplicate, let tabID = replacedTabID(side: side) {
        ctx.navigate(tabID: tabID, to: url)
      } else {
        ctx.createTab(url: url, options: TabOpenOptions(inSide: side, switchToTab: true, workspaceID: targetWorkspaceID, followsSiteRules: true))
      }
      finish()

    case .tab(let id, _):
      performTab(id, side: side, here: here, duplicate: duplicate)
      finish()

    case .workspace(let id):
      ctx.goToWorkspace(id)
      finish()

    case .goTo(let string):
      open(string, engine: snapshot.searchEngine, forceSearch: false, here: here && !duplicate, side: side)
      finish()

    case .search(let query):
      open(query, engine: snapshot.searchEngine, forceSearch: true, here: here && !duplicate, side: side)
      finish()

    case .command(let id):
      // Dismiss first: commands often present their own modal.
      finish()
      env.run(id)

    case let .reword(prompt, inSide):
      finish()
      if isPrivate { return ctx.showToast(.dewAgentOffInIncognito) }
      ctx.rewordPage(replacedTabID(side: inSide), prompt: prompt)

    case .optionFilter(let filter):
      switch filter {
      case .omnibox(let extensionID, _):
        guard !isPrivate else { return }
        if omniboxExtension?.id == extensionID {
          showAllOmniboxResults = true
          recompute()
          return
        }
        setOmniboxExtension(snapshot.extensions.first { $0.id == extensionID })
        highlightedIndex = 0
        requestOmniboxSuggestions()
      case .commandCategory(let category):
        expandedCategories.append(category)
        if filterValue == .command { recompute() } else { self.filter = .command }
      case .command:
        highlightedIndex = 0
        self.filter = .command
      default:
        self.filter = filter
        searchText = ""
      }

    case let .omnibox(extensionID, _, string):
      guard !isPrivate else { return }
      ctx.omniboxInputEntered(extensionID: extensionID, text: string, currentTab: here, inSide: side)
      finish()
    }
  }

  /// Tab rows: reopen closed tabs, ⌘ duplicate (into the current workspace), ⇧ bring into split screen, else jump
  /// (switching workspace). Where the bar's pages go is private (an incognito workspace, or a private page's URL edited in
  /// a mini-window): a page of another workspace opens there instead (`opensHere`). A private page's address never goes
  /// into a normal workspace or page (it would be saved, synced and added to history there).
  private func performTab(_ id: UUID, side: Bool, here: Bool, duplicate: Bool) {
    let ctx = env.context
    guard let tab = snapshot.tabByID[id] else { return }
    // ⌥⌘N's bar: an open page shows in a mini-window (a closed one opens there by its address).
    if opensInMiniWindow {
      if tab.isPendingDeletion || tab.workspaceID == nil || snapshot.pendingTabIDs.contains(id) {
        if let url = tab.url, !tab.isPrivate { ctx.openInMiniWindow(url) }
      } else {
        ctx.openInMiniWindow(tabID: id)
      }
      return
    }
    let mayOpenAddress = !tab.isPrivate || opensIntoPrivate
    if tab.isPendingDeletion || tab.workspaceID == nil || snapshot.pendingTabIDs.contains(id) || opensHere(tab) {
      guard let url = tab.url, mayOpenAddress else { return }
      open(url.absoluteString, engine: snapshot.searchEngine, forceSearch: false, here: here && !duplicate, side: side)
    } else if duplicate {
      if destinationWorkspaceID == snapshot.currentWorkspaceID {
        ctx.duplicateTabHere(id, inSide: side)
      } else if let url = tab.url, mayOpenAddress {
        // The edited page is in another workspace (a mini-window's): a copy of the address there.
        ctx.createTab(url: url, options: TabOpenOptions(inSide: side, switchToTab: true, createLast: createLastTab,
                                                        workspaceID: destinationWorkspaceID))
      }
    } else if side {
      if tab.workspaceID == destinationWorkspaceID {
        if tab.isInSideView { ctx.goToTab(id) } else { ctx.toggleTabInSideView(id) }
      } else if let url = tab.url, mayOpenAddress {
        ctx.createTab(url: url, options: TabOpenOptions(inSide: true, switchToTab: true, createLast: createLastTab,
                                                        workspaceID: targetWorkspaceID))
      }
    } else {
      ctx.goToTab(id)
    }
  }

  /// Lazy Search in an incognito workspace ("History, read only", 2026-10-12) lists your history and the
  /// pages of other workspaces too, read only: one chosen opens here, as a page of this workspace (in place with
  /// Replace), never by jumping out of it, and its visits add no history. Workspace rows still switch workspaces. The
  /// same for a private page's URL edited in a mini-window, whatever the main window shows: "here" is that page's
  /// workspace.
  private func opensHere(_ tab: TabSummary) -> Bool {
    opensIntoPrivate && tab.workspaceID != destinationWorkspaceID
  }

  /// The highlighted row's action text (`LazySearchAction.verb`), "Open here" for a page that opens in this incognito
  /// workspace (the mockup's).
  public func verb(for option: LazySearchOption?) -> String? {
    guard let option else { return nil }
    if opensIntoPrivate {
      switch option.action {
      case .tab(let id, _):
        if let tab = snapshot.tabByID[id], opensHere(tab) { return "Open here" }
      case let .historyItem(url, tabID, _):
        let tab = tabID.flatMap { snapshot.tabByID[$0] } ?? snapshot.history.first { $0.url == url }.flatMap { snapshot.linkedTab(of: $0) }
        if tab.map(opensHere) ?? true { return "Open here" }
      default:
        break
      }
    }
    return option.action.verb
  }

  /// Replace navigates the current main/split tab (the edited page when the bar
  /// edits one), else a new tab (in the edited page's workspace).
  private func open(_ string: String, engine: SearchEngine, forceSearch: Bool, here: Bool, side: Bool) {
    guard let url = SearchNavigation.url(for: string, engine: engine, forceSearch: forceSearch) else { return }
    let ctx = env.context
    if opensInMiniWindow { return ctx.openInMiniWindow(url) }
    if here, let tabID = replacedTabID(side: side) {
      ctx.navigate(tabID: tabID, to: url)
    } else {
      ctx.createTab(url: url, options: TabOpenOptions(inSide: side, switchToTab: true, createLast: createLastTab,
                                                      workspaceID: targetWorkspaceID, followsSiteRules: true))
    }
  }

  // MARK: - Async sources

  private func scheduleSuggestions() {
    suggestionsTask?.cancel()
    suggestionsTask = nil
    let query = text
    guard filterValue == nil, !query.trimmingCharacters(in: .whitespaces).isEmpty, !isPrivate else { return }
    let client = suggestionsClient
    let delay = suggestionsDebounce
    suggestionsTask = Task { [weak self] in
      do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
      guard let suggestions = try? await client.suggestions(for: query), !Task.isCancelled else { return }
      guard let self, self.text == query else { return }
      self.searchSuggestions = suggestions
    }
  }

  private func requestOmniboxSuggestions() {
    omniboxTask?.cancel()
    guard let ext = omniboxExtension, !isPrivate else { return }
    let query = text
    let ctx = env.context
    omniboxTask = Task { [weak self] in
      let result = await ctx.omniboxSuggestions(extensionID: ext.id, text: query)
      guard !Task.isCancelled, let self, self.omniboxExtension?.id == ext.id, self.text == query else { return }
      self.omniboxResult = result
      self.recompute()
    }
  }

  private func loadVisits() {
    guard visits == nil else { return }
    let loaded = env.context.historyVisits().sorted { $0.visitDate > $1.visitDate }
    visits = loaded
    visitInputs = loaded.enumerated().map { index, visit in
      LazySearchRanking.HistoryVisitInput(url: visit.url, title: visit.title, visitDate: visit.visitDate, payload: index)
    }
  }

  // MARK: - Options

  /// Rebuilds the sections for the current inputs.
  public func recompute() {
    computeCount += 1
    var built = LazySearchOptionsBuilder(model: self).build()
    // ⌥⌘N's bar floats over another app: only rows that open a page (in a mini-window). Workspaces, commands and the
    // like would act on the main window, out of sight behind that app.
    if opensInMiniWindow {
      built = built.map { section in
        var section = section
        section.options = section.options.filter { $0.action.opensPage }
        return section
      }
    }
    built = built.filter { !$0.options.isEmpty }
    let count = built.reduce(0) { $0 + $1.options.count }
    if highlightedIndex >= count { highlightedIndex = max(0, count - 1) }
    // The highlighted Search row searches the inline suggestion.
    if let suggestion = currentAutocompleteSuggestion, filterValue?.hasSeparateStructure != true {
      var offset = 0
      for s in built.indices {
        let local = highlightedIndex - offset
        if built[s].options.indices.contains(local) {
          if case .search = built[s].options[local].action {
            built[s].options[local].action = .search(query: suggestion)
            built[s].options[local].title = suggestion
            built[s].options[local].disabled = false
          }
          break
        }
        offset += built[s].options.count
      }
    }
    sections = built
    var flat: [LazySearchOption] = []
    var titles: [String] = []
    for section in built {
      flat += section.options
      titles += Array(repeating: section.title, count: section.options.count)
    }
    flatOptions = flat
    flatSectionTitles = titles
  }

  // Builder accessors.
  var visitInputList: [LazySearchRanking.HistoryVisitInput] { visitInputs }
  var visitList: [HistoryVisitEntry] { visits ?? [] }
  func setHistoryAllFound(_ value: Bool) { if allMatchingHistoryFound != value { allMatchingHistoryFound = value } }
}

private extension LazySearchAction {
  /// Opens or shows a page: what ⌥⌘N's bar lists (`LazySearchModel.opensInMiniWindow`).
  var opensPage: Bool {
    switch self {
    case .historyVisit, .historyItem, .tab, .goTo, .search: return true
    default: return false
    }
  }
}
