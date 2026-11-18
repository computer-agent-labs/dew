import SwiftUI

/// Preferences › Websites › Data: sites with stored data per profile (Personal, then every
/// other profile with data), multi-select, "Clear data (all websites)" /
/// "Clear data (N websites)".
struct WebsiteDataManagerView: View {
  let env: CommandEnvironment
  /// The page's intro line (a sheet's subtitle).
  static let intro = "Websites store data that can track you. Clearing it can sign you out."

  @State private var loaded = false
  /// (profile id or nil = Personal, records sorted by domain).
  @State private var stores: [(UUID?, [WebsiteDataRecord])] = []
  @State private var selectedStore: UUID?
  @State private var searchText = ""
  @State private var showDropDown = false
  @State private var toClear: Set<String> = []
  @State private var confirmClearAll = false

  private var visibleRecords: [WebsiteDataRecord] {
    let records = stores.first { $0.0 == selectedStore }?.1 ?? []
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return query.isEmpty ? records : records.filter { $0.domain.contains(query) }
  }

  private var buttonTitle: String {
    toClear.isEmpty ? "Clear all website data" : "Clear data for \(toClear.count) \("website".pluralize(count: toClear.count))"
  }

  var body: some View {
    SettingsListPage(intro: Self.intro, searchPlaceholder: "Search websites",
                     searchText: $searchText,
                     state: !loaded ? .loading : visibleRecords.isEmpty
                       ? .empty(searchText.isEmpty ? "No website data yet" : "No websites match “\(searchText)”") : .rows,
                     // Nothing picked clears the whole profile, every login in it: asked first (2026-11-06).
                     actionTitle: buttonTitle, actionID: "websites.clearData", action: { if toClear.isEmpty { confirmClearAll = true } else { clear() } }) {
      SettingsMenuButton(title: profileTitle(selectedStore), hasChoices: stores.count > 1, isPresented: $showDropDown, id: "websites.profile") {
        ForEach(stores.map(\.0), id: \.self) { id in
          SettingsMenuCell(title: storeProfile(id).name, selected: selectedStore == id, select: {
            selectedStore = id
            toClear = []
            showDropDown = false
          }) { ProfileBadge(profile: storeProfile(id), size: 18) }
        }
      }
    } rows: {
      ForEach(Array(visibleRecords.enumerated()), id: \.element.id) { index, record in
        if index > 0 { SettingsHairline() }
        SettingsSelectableRow(icon: URL(string: "https://\(record.domain)").map { .favicon(page: $0, fallback: "globe") } ?? .symbol("globe"),
                              title: record.domain, subtitle: record.kinds.sorted().joined(separator: ", "),
                              selected: toClear.contains(record.domain), hoverEnabled: !showDropDown) {
          if toClear.contains(record.domain) { toClear.remove(record.domain) } else { toClear.insert(record.domain) }
        }
      }
    }
    .task { await load() }
    .confirmationDialog("Clear all website data?", isPresented: $confirmClearAll) {
      Button("Clear all website data", role: .destructive) { clear() }
    } message: {
      Text("You'll be signed out of every website in the \(profileTitle(selectedStore)).")
    }
  }

  /// The profile of a store (nil: Personal).
  private func storeProfile(_ id: UUID?) -> BrowserProfile {
    let profiles = env.context.profiles
    return profiles.first { $0.id == (id ?? BrowserProfile.personalID) } ?? profiles.first(where: \.isPersonal) ?? .personal()
  }

  private func profileTitle(_ id: UUID?) -> String { "\(storeProfile(id).name) profile" }

  private func load() async {
    let ctx = env.context
    let defaults = await ctx.websiteDataRecords(profileID: nil).sorted { $0.domain < $1.domain }
    var loadedStores: [(UUID?, [WebsiteDataRecord])] = [(nil, defaults)]
    for profile in ctx.profiles where !profile.isPersonal {
      let records = await ctx.websiteDataRecords(profileID: profile.id).sorted { $0.domain < $1.domain }
      if !records.isEmpty { loadedStores.append((profile.id, records)) }
    }
    stores = loadedStores
    loaded = true
  }

  private func clear() {
    let store = selectedStore
    let domains = toClear.isEmpty ? nil : Array(toClear)
    Task {
      await env.context.clearWebsiteData(domains: domains, profileID: store)
      if let domains {
        stores = stores.map { id, records in (id, id == store ? records.filter { !domains.contains($0.domain) } : records) }
      } else {
        stores.removeAll { $0.0 == store && store != nil }
        if store == nil, let index = stores.firstIndex(where: { $0.0 == nil }) { stores[index].1 = [] }
      }
      toClear = []
    }
  }
}
