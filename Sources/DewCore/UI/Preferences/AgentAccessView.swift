import SwiftUI

/// Settings › AI › Agent access: what the person answered when agents asked to read or control a site, or use its tools
/// (`AgentGrantStore`), one row per agent and site as Data has one per site ("Access, Tools"), laid out as Websites ›
/// Data is (`SettingsListPage`): found by site, narrowed to one agent with the menu, picked by clicking, removed with
/// the button at the bottom (what's picked, else all answers, or all of the chosen agent's, whatever the search, as
/// Data's button clears all). A page of its own, so the Advanced tab stays one row however many answers there are.
/// Nothing here adds an answer: only the question does, so `dew` can't give itself permission.
struct AgentAccessView: View {
  let store: AgentGrantStore?
  /// The link back to AI; nil in a sheet over Settings (its ✕ closes it).
  let back: (() -> Void)?
  /// The page's intro line (a sheet's subtitle).
  static let intro = "Dew asks the first time an agent uses a site. Remove an answer to be asked again."

  @State private var searchText = ""
  /// The agent the list is narrowed to (`AgentIdentity.key`); nil: all of them.
  @State private var agentKey: String?
  @State private var showDropDown = false
  /// Picked rows (`Row.id`).
  @State private var toRemove: Set<String> = []

  /// An agent's answers about one site, access and tools (or its every-site answer): one row, removed together.
  struct Row: Identifiable {
    var agentKey: String
    var agentName: String
    var title: String
    var everySite: Bool
    var grants: [AgentGrant]
    /// Stable for a site whatever it covers ("|" is in no agent key or site).
    var id: String { "\(agentKey)|\(everySite ? "everySite" : title)" }
    /// The row's id for E2E: `agentGrant.<agent>.<site>`, or `.everySite`.
    var elementID: String { "agentGrant.\(agentKey).\(everySite ? "everySite" : title)" }
  }

  /// Answers, in `AgentGrantStore.byAgent`'s order, as rows: an agent's access and tools answers about a site together.
  /// `names`: what each agent is called (`byAgent`'s, which say who signed agents of the same name), by key.
  static func rows(_ grants: [AgentGrant], names: [String: String] = [:]) -> [Row] {
    var rows: [Row] = []
    for grant in grants {
      let row = Row(agentKey: grant.agentKey, agentName: names[grant.agentKey] ?? grant.agentName, title: title(grant),
                    everySite: grant.everySite, grants: [grant])
      if let index = rows.firstIndex(where: { $0.id == row.id }) { rows[index].grants.append(grant) } else { rows.append(row) }
    }
    return rows
  }

  static func title(_ grant: AgentGrant) -> String {
    if grant.kind == .workspace { return "Workspace “\(grant.title ?? "untitled")”" }
    return grant.everySite ? "Every site" : grant.site
  }

  /// How long an answer holds, when it's not for good: an answer that lasts is always an allow (Don't allow and Allow
  /// once last a session or a command), so "Always" says nothing and is left out (2026-11-04). Every site goes by
  /// the same rule; what it means is said on the question, where it's chosen.
  static func describe(_ grant: AgentGrant) -> String? {
    switch (grant.scope, grant.allowed) {
    case (.always, true): return nil
    case (.always, false): return "Not allowed"
    case (.session, true): return "This session"
    case (.session, false): return "Not allowed this session"
    case (.once, _): return "Next command only"
    }
  }

  /// What a row's answers cover, then how long they hold when not for good, a part of its own (2026-11-05):
  /// "Access, Tools", "Access, Tools · This session"; answers that hold differently each say theirs, "Access · This
  /// session, Tools".
  static func covers(_ grants: [AgentGrant]) -> String {
    let name = { (grant: AgentGrant) in
      switch grant.kind { case .tools: "Tools"; case .workspace: "Full control"; case .control: "Access" }
    }
    let limits = grants.map(describe)
    if Set(limits).count == 1 {
      return ([grants.map(name).joined(separator: ", ")] + [limits[0]].compactMap { $0 }).joined(separator: " · ")
    }
    return grants.map { ([name($0)] + [describe($0)].compactMap { $0 }).joined(separator: " · ") }.joined(separator: ", ")
  }

  /// A row's subtitle: the agent's name when the list shows every agent, then what its answers cover, as Data lists what
  /// a site keeps ("Codex · Access, Tools", "Codex · Access this session, Tools"; with one agent chosen, "Access, Tools").
  static func subtitle(_ row: Row, showingAgent: Bool) -> String {
    [showingAgent ? row.agentName : nil, covers(row.grants)].compactMap { $0 }.joined(separator: " · ")
  }

  /// The button at the bottom: what's picked, else all answers (all of one agent's when one is chosen), search aside.
  static func actionTitle(picked: Int, agentName: String?) -> String {
    if picked > 0 { return "Remove \(picked) \("answer".pluralize(count: picked))" }
    return agentName.map { "Remove \($0)'s answers" } ?? "Remove all answers"
  }

  /// The chosen agent, while it still has answers.
  private func chosen(_ store: AgentGrantStore) -> (agentKey: String, agentName: String, grants: [AgentGrant])? {
    store.byAgent.first { $0.agentKey == agentKey }
  }

  /// The picked rows that still have answers, shown or not: a search that hides one doesn't drop it.
  static func picked(_ ids: Set<String>, in store: AgentGrantStore?) -> [Row] {
    let groups = store?.byAgent ?? []
    return rows(groups.flatMap(\.grants), names: names(groups)).filter { ids.contains($0.id) }
  }

  static func names(_ groups: [(agentKey: String, agentName: String, grants: [AgentGrant])]) -> [String: String] {
    Dictionary(groups.map { ($0.agentKey, $0.agentName) }, uniquingKeysWith: { first, _ in first })
  }

  /// The rows shown: the chosen agent's (or every agent's, agent by agent), whose site matches the search ("every site"
  /// finds the every-site ones).
  private func shown(_ store: AgentGrantStore) -> [Row] {
    let groups = store.byAgent
    let rows = Self.rows(chosen(store)?.grants ?? groups.flatMap(\.grants), names: Self.names(groups))
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return query.isEmpty ? rows : rows.filter { $0.title.lowercased().contains(query) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let back { SettingsBackLink("AI", id: "preferences.agentAccess.back", action: back) }
      page
    }
    .frame(height: back == nil ? nil : SettingsMetrics.pageHeight, alignment: .top)
    .onAppear { store?.prune() }
    // The chosen agent with nothing left (removed here or elsewhere): back to all agents for good, not narrowed again
    // by a later answer of its.
    .onChange(of: store?.byAgent.map(\.agentKey) ?? []) { _, keys in
      if let key = agentKey, !keys.contains(key) { agentKey = nil }
    }
  }

  @ViewBuilder private var page: some View {
    let groups = store?.byAgent ?? []
    let agent = store.flatMap(chosen)
    let rows = store.map(shown) ?? []
    let picked = Self.picked(toRemove, in: store)
    SettingsListPage(intro: Self.intro, searchPlaceholder: "Search sites",
                     searchText: $searchText,
                     state: rows.isEmpty ? .empty(groups.isEmpty ? "No agent has asked yet. Sites show here after you answer." : "No sites match “\(searchText)”") : .rows,
                     actionTitle: Self.actionTitle(picked: picked.count, agentName: agent?.agentName), actionID: "agentAccess.remove",
                     action: { remove(picked: picked, agent: agent?.agentKey) }) {
      SettingsMenuButton(title: agent?.agentName ?? "All agents", hasChoices: groups.count > 1, isPresented: $showDropDown, id: "agentAccess.agent") {
        SettingsMenuCell(title: "All agents", selected: agent == nil, id: "agentAccess.all") { choose(nil) }
        ForEach(groups, id: \.agentKey) { group in
          SettingsMenuCell(title: group.agentName, selected: agent?.agentKey == group.agentKey, id: "agentAccess.\(group.agentKey)") {
            choose(group.agentKey)
          }
        }
      }
    } rows: {
      ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
        if index > 0 { SettingsHairline() }
        SettingsSelectableRow(icon: Self.icon(row.grants[0]), title: row.title, subtitle: Self.subtitle(row, showingAgent: agent == nil),
                              selected: toRemove.contains(row.id), hoverEnabled: !showDropDown, id: row.elementID) {
          if toRemove.contains(row.id) { toRemove.remove(row.id) } else { toRemove.insert(row.id) }
        }
      }
    }
  }

  /// The site's icon, as Data's rows have; a globe for every site.
  static func icon(_ grant: AgentGrant) -> IconSpec {
    // Files, the engine's own pages and addresses (`AgentSite.site`) have no favicon to fetch.
    if grant.kind == .workspace { return .symbol("macwindow") }
    guard !grant.everySite, grant.site.contains("."), !grant.site.contains(":"), let page = URL(string: "https://\(grant.site)") else {
      return .symbol("globe")
    }
    return .favicon(page: page, fallback: "globe")
  }

  private func choose(_ key: String?) {
    agentKey = key
    toRemove = []
    showDropDown = false
  }

  private func remove(picked: [Row], agent: String?) {
    guard let store else { return }
    if !picked.isEmpty {
      picked.flatMap(\.grants).forEach { store.remove(id: $0.id) }
    } else if let agent {
      store.removeAll(agentKey: agent)
    } else {
      store.byAgent.forEach { store.removeAll(agentKey: $0.agentKey) }
    }
    toRemove = []
  }
}
