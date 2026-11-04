import SwiftUI

/// Settings › Advanced › Agent access: what the person answered when agents asked to read or control a site
/// (`AgentGrantStore`), laid out as Websites › Data is (`SettingsListPage`): found by site, narrowed to one agent with
/// the menu, picked by clicking, removed with the button at the bottom (what's picked, else all answers, or all of the
/// chosen agent's, whatever the search, as Data's button clears all). A page of its own, so the Advanced tab stays one
/// row however many answers there are. Nothing here adds an answer: only the question does, so `dew` can't give itself
/// permission.
struct AgentAccessView: View {
  let store: AgentGrantStore?
  let back: () -> Void
  @State private var searchText = ""
  /// The agent the list is narrowed to (`AgentIdentity.key`); nil: all of them.
  @State private var agentKey: String?
  @State private var showDropDown = false
  @State private var toRemove: Set<String> = []

  /// The link row's subtitle: the agents by name ("Claude Code and Codex", "Claude Code, Codex and 2 others"). The row
  /// shows only once there's an answer.
  static func summary(_ store: AgentGrantStore) -> String {
    let names = store.byAgent.map(\.agentName)
    switch names.count {
    case 0: return ""
    case 1: return names[0]
    case 2: return "\(names[0]) and \(names[1])"
    case 3: return "\(names[0]), \(names[1]) and \(names[2])"
    default: return "\(names[0]), \(names[1]) and \(names.count - 2) others"
    }
  }

  static func title(_ grant: AgentGrant) -> String { grant.everySite ? "Every site" : grant.site }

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

  /// A row's subtitle: the agent's name when the list shows every agent, then how long the answer holds ("Codex",
  /// "Codex · This session"; with one agent chosen, "This session" or nothing).
  static func subtitle(_ grant: AgentGrant, showingAgent: Bool) -> String {
    [showingAgent ? grant.agentName : nil, describe(grant)].compactMap { $0 }.joined(separator: " · ")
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

  /// The answers shown: the chosen agent's (or every agent's, agent by agent), whose site matches the search ("every
  /// site" finds the every-site ones).
  private func shown(_ store: AgentGrantStore) -> [AgentGrant] {
    let grants = chosen(store)?.grants ?? store.byAgent.flatMap(\.grants)
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return query.isEmpty ? grants : grants.filter { Self.title($0).lowercased().contains(query) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      SettingsBackLink("Advanced", id: "preferences.agentAccess.back", action: back)
      page
    }
    .frame(height: SettingsMetrics.pageHeight, alignment: .top)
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
    let grants = store.map(shown) ?? []
    let picked = toRemove.intersection(Set((store?.grants ?? []).map(\.id)))
    SettingsListPage(intro: "Dew asks the first time an agent uses a site. Remove an answer to be asked again.", searchPlaceholder: "Search sites",
                     searchText: $searchText,
                     state: grants.isEmpty ? .empty(groups.isEmpty ? "No agent has asked yet" : "No sites match “\(searchText)”") : .rows,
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
      ForEach(Array(grants.enumerated()), id: \.element.id) { index, grant in
        if index > 0 { SettingsHairline() }
        SettingsSelectableRow(icon: Self.icon(grant), title: Self.title(grant), subtitle: Self.subtitle(grant, showingAgent: agent == nil),
                              selected: picked.contains(grant.id), hoverEnabled: !showDropDown,
                              id: "agentGrant.\(grant.agentKey).\(grant.everySite ? "everySite" : grant.site)") {
          if toRemove.contains(grant.id) { toRemove.remove(grant.id) } else { toRemove.insert(grant.id) }
        }
      }
    }
  }

  /// The site's icon, as Data's rows have; a globe for every site.
  static func icon(_ grant: AgentGrant) -> IconSpec {
    // Files, the engine's own pages and addresses (`AgentSite.site`) have no favicon to fetch.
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

  private func remove(picked: Set<String>, agent: String?) {
    guard let store else { return }
    if !picked.isEmpty {
      picked.forEach { store.remove(id: $0) }
    } else if let agent {
      store.removeAll(agentKey: agent)
    } else {
      store.byAgent.forEach { store.removeAll(agentKey: $0.agentKey) }
    }
    toRemove = []
  }
}
