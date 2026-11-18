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

  typealias Row = AgentAccessText.Row

  static func rows(_ grants: [AgentGrant], names: [String: String] = [:]) -> [Row] { AgentAccessText.rows(grants, names: names) }
  static func title(_ grant: AgentGrant) -> String { AgentAccessText.title(grant) }
  static func describe(_ grant: AgentGrant) -> String? { AgentAccessText.describe(grant) }
  static func covers(_ grants: [AgentGrant]) -> String { AgentAccessText.covers(grants) }
  static func subtitle(_ row: Row, showingAgent: Bool) -> String { AgentAccessText.subtitle(row, showingAgent: showingAgent) }
  static func actionTitle(picked: Int, agentName: String?) -> String { AgentAccessText.actionTitle(picked: picked, agentName: agentName) }

  /// The chosen agent, while it still has answers.
  private func chosen(_ store: AgentGrantStore) -> (agentKey: String, agentName: String, grants: [AgentGrant])? {
    store.byAgent.first { $0.agentKey == agentKey }
  }

  static func picked(_ ids: Set<String>, in store: AgentGrantStore?) -> [Row] { AgentAccessText.picked(ids, in: store) }
  static func names(_ groups: [(agentKey: String, agentName: String, grants: [AgentGrant])]) -> [String: String] {
    AgentAccessText.names(groups)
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

  static func icon(_ grant: AgentGrant) -> IconSpec { AgentAccessText.icon(grant) }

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
