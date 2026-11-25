import SwiftUI

/// Preferences › Websites › Data. Load just the selected profile's records when the sheet opens or the selection changes.
struct WebsiteDataManagerView: View {
  let env: CommandEnvironment
  /// The page's intro line (a sheet's subtitle).
  static let intro = "Websites store data that can track you. Clearing it can sign you out."

  @State private var inventory: WebsiteDataInventory?
  @State private var selectedStore: UUID?
  @State private var searchText = ""
  @State private var showDropDown = false
  @State private var toClear: Set<String> = []
  @State private var confirmClearAll = false
  @State private var clearing = false
  @State private var clearProblem: String?

  private var visibleRecords: [WebsiteDataRecord] {
    let records = inventory?.records ?? []
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return query.isEmpty ? records : records.filter { $0.domain.contains(query) }
  }

  private var buttonTitle: String {
    if clearing { return "Clearing…" }
    return toClear.isEmpty ? "Clear all website data" : "Clear data for \(toClear.count) \("website".pluralize(count: toClear.count))"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      if inventory?.includesSiteStorage == false {
        Text("This Chromium engine lists cookies only. Other website data may still be stored.")
          .font(SettingsMetrics.subtitleFont)
          .foregroundStyle(.secondary)
          .e2eFrame("preferences.websiteData.limitedInventory")
      }
      SettingsListPage(intro: Self.intro, searchPlaceholder: "Search websites",
                     searchText: $searchText,
                     state: inventory == nil ? .loading : visibleRecords.isEmpty
                       ? .empty(searchText.isEmpty ? "No website data listed" : "No websites match “\(searchText)”") : .rows,
                     // Nothing picked clears the whole profile, every login in it: asked first (2026-11-06).
                     actionTitle: buttonTitle, actionID: "websites.clearData", action: { if toClear.isEmpty { confirmClearAll = true } else { clear() } },
                     showsActionWhenEmpty: searchText.isEmpty, actionDisabled: inventory == nil || clearing) {
        SettingsMenuButton(title: profileTitle(selectedStore), hasChoices: env.context.profiles.count > 1,
                           isPresented: $showDropDown, id: "websites.profile") {
          ForEach(env.context.profiles) { profile in
            let id = profile.isPersonal ? nil : profile.id
            SettingsMenuCell(title: profile.name, selected: selectedStore == id, select: {
              if id != selectedStore {
                inventory = nil
                selectedStore = id
                toClear = []
              }
              showDropDown = false
            }) { ProfileBadge(profile: profile, size: 18) }
          }
        }
        .disabled(clearing)
      } rows: {
        ForEach(Array(visibleRecords.enumerated()), id: \.element.id) { index, record in
          if index > 0 { SettingsHairline() }
          SettingsSelectableRow(icon: URL(string: "https://\(record.domain)").map { .favicon(page: $0, fallback: "globe") } ?? .symbol("globe"),
                                title: record.domain, subtitle: record.kinds.joined(separator: ", "),
                                selected: toClear.contains(record.domain), hoverEnabled: !showDropDown) {
            if toClear.contains(record.domain) { toClear.remove(record.domain) } else { toClear.insert(record.domain) }
          }
          .disabled(clearing)
        }
      }
    }
    .task(id: selectedStore) { await load(selectedStore) }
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

  private func load(_ store: UUID?) async {
    let result = await env.context.websiteDataInventory(profileID: store)
    guard !Task.isCancelled, selectedStore == store else { return }
    inventory = result
  }

  private func clear() {
    guard !clearing else { return }
    let store = selectedStore
    let domains = toClear.isEmpty ? nil : Array(toClear)
    clearing = true
    Task {
      let result = await env.context.clearWebsiteData(domains: domains, profileID: store)
      await load(store)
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
