import Foundation

/// Everything Lazy Search reads from the app, captured once per presentation (old: per-keystroke Core Data fetches on a
/// private context). History is pre-sorted and pre-tokenised, so a keystroke only scans prepared candidates.
public struct LazySearchSnapshot: Sendable {
  public struct CommandRowSnapshot: Sendable {
    public var id: CommandID
    public var row: CommandRow
    public var keycaps: [String]
    /// `"{title lowercased} {keywords}"` tokens (palette matching).
    public var tokens: SearchTokens
    /// Lowercased title tokens ("New Features" matching).
    public var titleTokens: SearchTokens

    public init(id: CommandID, row: CommandRow, keycaps: [String]) {
      self.id = id; self.row = row; self.keycaps = keycaps
      tokens = SearchTokens(row.searchText)
      titleTokens = SearchTokens(row.title.lowercased())
    }
  }

  /// A top-hit candidate mapped back to its page (and open tab).
  public struct TopHit: Sendable, Equatable {
    public var entry: HistoryEntry?
    public var tab: TabSummary?
    public var title: String
    public var url: URL
  }

  /// Every workspace (hidden ones included, for "already open in …").
  public var workspaces: [WorkspaceSummary]
  public var currentWorkspaceID: UUID?
  /// Open tabs of every workspace (pending-deletion ones included).
  public var tabs: [TabSummary]
  /// Recently closed ("limbo") tabs.
  public var recentlyClosedTabs: [TabSummary]
  public var primaryTabID: UUID?
  public var secondaryTabID: UUID?
  /// History items sorted by `visitScore` descending.
  public var history: [HistoryEntry]
  public var currentWorkspaceTopHits: [HistoryEntry]
  public var commands: [CommandRowSnapshot]
  public var extensions: [ExtensionSummary]
  public var searchEngine: SearchEngine
  public var walkthroughOnPagesStep: Bool

  // Derived indexes.
  public private(set) var tabByID: [UUID: TabSummary] = [:]
  public private(set) var workspaceByID: [UUID: WorkspaceSummary] = [:]
  /// Tabs that are recently closed or pending deletion.
  public private(set) var pendingTabIDs: Set<UUID> = []
  public private(set) var tabCandidates: [LazySearchRanking.SearchCandidate] = []
  public private(set) var historyCandidates: [LazySearchRanking.SearchCandidate] = []
  /// Index into `history` of each tab's history item.
  public private(set) var tabEntryIndex: [Int?] = []
  /// Ranked domains for inline autocompletion.
  public private(set) var domains: [String] = []
  public private(set) var domainSet: Set<String> = []

  public init(workspaces: [WorkspaceSummary] = [], currentWorkspaceID: UUID? = nil, tabs: [TabSummary] = [], recentlyClosedTabs: [TabSummary] = [],
              primaryTabID: UUID? = nil, secondaryTabID: UUID? = nil, history: [HistoryEntry] = [],
              currentWorkspaceTopHits: [HistoryEntry] = [], commands: [CommandRowSnapshot] = [], extensions: [ExtensionSummary] = [],
              searchEngine: SearchEngine = .google, walkthroughOnPagesStep: Bool = false,
              now: Date = Date(), historyTokens: [UUID: LazySearchIndexCache.Cached] = [:], domains: [String]? = nil) {
    self.workspaces = workspaces; self.currentWorkspaceID = currentWorkspaceID; self.tabs = tabs; self.recentlyClosedTabs = recentlyClosedTabs
    self.primaryTabID = primaryTabID; self.secondaryTabID = secondaryTabID
    // `historyEntries()` is expected sorted by score already; only sort when it isn't.
    let sorted = zip(history, history.dropFirst()).allSatisfy { $0.visitScore >= $1.visitScore }
    self.history = sorted ? history : LazySearchRanking.stableSorted(history) { $0.visitScore > $1.visitScore }
    self.currentWorkspaceTopHits = currentWorkspaceTopHits; self.commands = commands; self.extensions = extensions
    self.searchEngine = searchEngine; self.walkthroughOnPagesStep = walkthroughOnPagesStep
    buildIndexes(now: now, historyTokens: historyTokens, domains: domains)
  }

  /// Captures the app state for a new Lazy Search presentation.
  @MainActor
  public static func capture(_ env: CommandEnvironment) -> LazySearchSnapshot {
    let ctx = env.context
    let t0 = CmdPerfTrace.now
    let commands = CmdPerfTrace.time("cap.commands") { env.paletteCommands().map { CommandRowSnapshot(id: $0.id, row: $0.row, keycaps: $0.shortcutStrings) } }
    let history = CmdPerfTrace.time("cap.history") { env.syntheticHistory.isEmpty ? ctx.historyEntries()
      : (ctx.historyEntries() + env.syntheticHistory).sorted { $0.visitScore > $1.visitScore } }
    CmdPerfTrace.time("cap.cacheUpdate") { env.lazySearchCache.update(history) }
    let workspaces = CmdPerfTrace.time("cap.workspaces") { ctx.workspaces }
    let tabs = CmdPerfTrace.time("cap.tabs") { ctx.tabs }
    let closed = CmdPerfTrace.time("cap.closed") { ctx.recentlyClosedTabs }
    let top = CmdPerfTrace.time("cap.topHits") { ctx.currentWorkspaceID.map { ctx.workspaceTopHits($0) } ?? [] }
    let domains = CmdPerfTrace.time("cap.domains") { env.lazySearchCache.rankedDomains(history, now: env.now()) }
    let exts = CmdPerfTrace.time("cap.exts") { env.activeExtensions }
    let r = CmdPerfTrace.time("cap.init") { LazySearchSnapshot(
      workspaces: workspaces, currentWorkspaceID: ctx.currentWorkspaceID, tabs: tabs, recentlyClosedTabs: closed,
      primaryTabID: ctx.primaryTabID, secondaryTabID: ctx.secondaryTabID, history: history,
      currentWorkspaceTopHits: top, commands: commands,
      extensions: exts, searchEngine: env.settings.settings.preferredSearchEngine,
      walkthroughOnPagesStep: ctx.chrome.walkthroughOnPagesStep,
      now: env.now(), historyTokens: env.lazySearchCache.table, domains: domains) }
    CmdPerfTrace.log(String(format: "cap.total %.2fms tabs=%d history=%d", CmdPerfTrace.now - t0, tabs.count, history.count))
    return r
  }

  public var currentWorkspace: WorkspaceSummary? { currentWorkspaceID.flatMap { workspaceByID[$0] } }
  public var visibleWorkspaces: [WorkspaceSummary] { workspaces }
  public var isPrivateWorkspace: Bool { currentWorkspace?.isPrivate ?? false }

  /// A history row's title: tab custom title › tab title › history custom title › last non-empty visit title.
  public static func title(tab: TabSummary?, entry: HistoryEntry?) -> String {
    if let tab {
      if let overridden = tab.overriddenTitle { return overridden }
      if !tab.title.isEmpty || entry == nil { return tab.title }
    }
    return entry?.displayTitle ?? ""
  }

  /// A history item is "open" while one of its visits belongs to a tab that isn't pending deletion.
  public func isOpen(_ entry: HistoryEntry) -> Bool {
    entry.linkedTabIDs.contains { !pendingTabIDs.contains($0) }
  }

  /// The most recent tab (open or recently closed) showing a history item.
  public func linkedTab(of entry: HistoryEntry) -> TabSummary? {
    entry.linkedTabIDs.reversed().lazy.compactMap { tabByID[$0] }.first
  }

  /// The page a ranked candidate stands for (`t<i>` = `tabs[i]`, `h<i>` = `history[i]`).
  public func topHit(forKey key: String) -> TopHit? {
    guard let index = Int(key.dropFirst()) else { return nil }
    switch key.first {
    case "t":
      guard tabs.indices.contains(index) else { return nil }
      let tab = tabs[index]
      let entry = tabEntryIndex[index].map { history[$0] }
      guard let url = entry?.url ?? tab.url else { return nil }
      return TopHit(entry: entry, tab: tab, title: Self.title(tab: tab, entry: entry), url: url)
    case "h":
      guard history.indices.contains(index) else { return nil }
      let entry = history[index]
      return TopHit(entry: entry, tab: nil, title: entry.displayTitle, url: entry.url)
    default:
      return nil
    }
  }

  private mutating func buildIndexes(now: Date, historyTokens: [UUID: LazySearchIndexCache.Cached], domains precomputedDomains: [String]?) {
    tabByID = Dictionary((tabs + recentlyClosedTabs).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    workspaceByID = Dictionary(workspaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    pendingTabIDs = Set(tabs.filter(\.isPendingDeletion).map(\.id)).union(recentlyClosedTabs.map(\.id))

    // History item of each tab: its linked entry, else (tabs the app didn't link) the first entry with its URL.
    let linkedIDs = Set(tabs.compactMap(\.historyEntryID))
    let unlinkedURLs = Set(tabs.filter { $0.historyEntryID == nil }.compactMap(\.url))
    var indexByID: [UUID: Int] = [:]
    var indexByURL: [URL: Int] = [:]
    for (index, entry) in history.enumerated() {
      if linkedIDs.contains(entry.id) { indexByID[entry.id] = index }
      if !unlinkedURLs.isEmpty, indexByURL[entry.url] == nil, unlinkedURLs.contains(entry.url) { indexByURL[entry.url] = index }
    }
    tabEntryIndex = tabs.map { tab in tab.historyEntryID.flatMap { indexByID[$0] } ?? tab.url.flatMap { indexByURL[$0] } }

    // New pages never match.
    tabCandidates = tabs.indices.compactMap { index in
      let tab = tabs[index]
      guard !tab.isNewPage else { return nil }
      let entry = tabEntryIndex[index].map { history[$0] }
      guard let url = entry?.url ?? tab.url else { return nil }
      return LazySearchRanking.SearchCandidate(
        url: url, title: Self.title(tab: tab, entry: entry), visitCountScore: entry?.visitScore ?? 0,
        hasOverriddenTitle: tab.overriddenTitle != nil, isInCurrentWorkspace: tab.workspaceID == currentWorkspaceID, isOpenTab: true,
        key: "t\(index)")
    }
    var pages: [LazySearchRanking.SearchCandidate] = []
    pages.reserveCapacity(history.count)
    for (index, entry) in history.enumerated() where !isOpen(entry) {
      let title = entry.displayTitle
      let cached = historyTokens[entry.id].flatMap { $0.title == title ? $0.tokens : nil }
      let candidate = LazySearchRanking.SearchCandidate(
        url: entry.url, title: title, visitCountScore: entry.visitScore,
        hasOverriddenTitle: entry.overriddenTitle != nil, isInCurrentWorkspace: false, isOpenTab: false, key: "h\(index)", tokens: cached)
      pages.append(candidate)
    }
    historyCandidates = pages

    domains = precomputedDomains
      ?? LazySearchRanking.rankDomains(history: LazySearchRanking.domainInputs(from: history), defaults: LazySearchRanking.defaultDomains, now: now)
    domainSet = Set(domains)
  }
}
