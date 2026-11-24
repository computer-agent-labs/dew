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
  @State private var clearing = false
  @State private var clearProblem: String?

  private var visibleRecords: [WebsiteDataRecord] {
    let records = stores.first { $0.0 == selectedStore }?.1 ?? []
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return query.isEmpty ? records : records.filter { $0.domain.contains(query) }
  }

  private var buttonTitle: String {
    if clearing { return "Clearing…" }
    return toClear.isEmpty ? "Clear all website data" : "Clear data for \(toClear.count) \("website".pluralize(count: toClear.count))"
  }

  var body: some View {
    SettingsListPage(intro: Self.intro, searchPlaceholder: "Search websites",
                     searchText: $searchText,
                     state: !loaded ? .loading : visibleRecords.isEmpty
                       ? .empty(searchText.isEmpty ? "No websites with cookies" : "No websites match “\(searchText)”") : .rows,
                     // Nothing picked clears the whole profile, every login in it: asked first (2026-11-06).
                     actionTitle: buttonTitle, actionID: "websites.clearData", action: { if toClear.isEmpty { confirmClearAll = true } else { clear() } },
                     showsActionWhenEmpty: searchText.isEmpty, actionDisabled: !loaded || clearing) {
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
    .alert("Website data", isPresented: Binding(get: { clearProblem != nil }, set: { if !$0 { clearProblem = nil } })) {
      Button("OK") { clearProblem = nil }
    } message: {
      Text(clearProblem ?? "")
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
      loadedStores.append((profile.id, records))
    }
    stores = loadedStores
    if let selectedStore, !stores.contains(where: { $0.0 == selectedStore }) { self.selectedStore = nil }
    loaded = true
  }

  private func clear() {
    guard !clearing else { return }
    let store = selectedStore
    let domains = toClear.isEmpty ? nil : Array(toClear)
    clearing = true
    Task {
      let result = await env.context.clearWebsiteData(domains: domains, profileID: store)
      await load()
      if selectedStore == store { toClear.formIntersection(visibleRecords.map(\.domain)) }
      switch result {
      case .cleared: break
      case .partial: clearProblem = "Cookies were cleared. Some other website data may still be stored."
      case .failed: clearProblem = "Dew couldn't finish clearing the selected website data."
      }
      clearing = false
    }
  }
}
