import SwiftUI

/// Preferences › Websites › Data: sites with stored data per profile (default + workspaces with
/// their own store), multi-select, "Clear data (all websites)" / "Clear data (N websites)".
struct WebsiteDataManagerView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment

  @State private var loaded = false
  /// (workspace id or nil = default profile, records sorted by domain).
  @State private var stores: [(UUID?, [WebsiteDataRecord])] = []
  @State private var selectedStore: UUID?
  @State private var searchText = ""
  @State private var showDropDown = false
  @State private var toClear: Set<String> = []
  @State private var profileHovered = false

  private var visibleRecords: [WebsiteDataRecord] {
    let records = stores.first { $0.0 == selectedStore }?.1 ?? []
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return query.isEmpty ? records : records.filter { $0.domain.contains(query) }
  }

  private var buttonTitle: String {
    toClear.isEmpty ? "Clear all website data" : "Clear data for \(toClear.count) \("website".pluralize(count: toClear.count))"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("Websites store data that can track you. Clearing it can sign you out.")
        .font(SettingsMetrics.subtitleFont)
        .foregroundColor(SettingsMetrics.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 6)
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)

      VStack(spacing: 10) {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
          PrefSearchField(placeholder: "Search websites", text: $searchText)
          profileButton
        }
        if loaded && visibleRecords.isEmpty {
          Text(searchText.isEmpty ? "No website data yet" : "No websites match “\(searchText)”")
            .font(SettingsMetrics.titleFont)
            .foregroundColor(SettingsMetrics.secondaryText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if loaded {
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(Array(visibleRecords.enumerated()), id: \.element.id) { index, record in
                if index > 0 { SettingsHairline() }
                WebsiteDataRow(record: record, selected: toClear.contains(record.domain), hoverEnabled: !showDropDown) {
                  if toClear.contains(record.domain) { toClear.remove(record.domain) } else { toClear.insert(record.domain) }
                }
              }
            }
            .padding(1)
          }
          .settingsCard()
        } else {
          LoadingEllipsisText(text: "loading")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }

      // Neutral, like "Log out" and "Reset"; the confirmation alert carries the warning.
      SettingsButton(buttonTitle, id: "websites.clearData", action: clear)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.bottom, 10)
        .animationWrapper(.interactiveSpring(), value: toClear.isEmpty)
    }
    .task { await load() }
  }

  private var profileButton: some View {
    Button {
      guard stores.count > 1 else { return }
      showDropDown.toggle()
    } label: {
      HStack(spacing: 5) {
        Text(profileTitle(selectedStore))
        Image(systemName: "chevron.down")
      }
      .foregroundColor(.secondary)
      .padding(.horizontal, 10)
      .frame(height: 32)
      .background(theme.accent.opacity(profileHovered ? 0.1 : 0))
    }
    .buttonStyle(.plain)
    .cmdHover { profileHovered = $0 }
    .popover(isPresented: Binding(get: { showDropDown && stores.count > 1 }, set: { showDropDown = $0 }), arrowEdge: .bottom) {
      VStack(spacing: 0) {
        ForEach(stores.map(\.0), id: \.self) { id in
          ProfileCell(icon: id.flatMap(workspace)?.iconSpec ?? .symbol("globe"), title: id.flatMap(workspace)?.title ?? "All workspaces",
                      isDefault: id == nil, selected: selectedStore == id) {
            selectedStore = id
            toClear = []
            showDropDown = false
          }
        }
      }
    }
    .background(theme.background.highlighted(.low))
    .smoothCornerRadius(5)
  }

  private func workspace(_ id: UUID) -> WorkspaceSummary? { env.context.workspaces.first { $0.id == id } }

  private func profileTitle(_ id: UUID?) -> String {
    guard let id, let workspace = workspace(id) else { return "default profile" }
    return IconText.titleWithIcon(workspace)
  }

  private func load() async {
    let ctx = env.context
    let defaults = await ctx.websiteDataRecords(workspaceID: nil).sorted { $0.domain < $1.domain }
    var loadedStores: [(UUID?, [WebsiteDataRecord])] = [(nil, defaults)]
    for workspace in ctx.workspaces where !workspace.isPrivate {
      let records = await ctx.websiteDataRecords(workspaceID: workspace.id).sorted { $0.domain < $1.domain }
      if !records.isEmpty { loadedStores.append((workspace.id, records)) }
    }
    stores = loadedStores
    loaded = true
  }

  private func clear() {
    let store = selectedStore
    let domains = toClear.isEmpty ? nil : Array(toClear)
    Task {
      await env.context.clearWebsiteData(domains: domains, workspaceID: store)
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

private struct WebsiteDataRow: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let record: WebsiteDataRecord
  let selected: Bool
  let hoverEnabled: Bool
  let toggle: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 0) {
        IconGlyph(icon: URL(string: "https://\(record.domain)").map { .favicon(page: $0, fallback: "globe") } ?? .symbol("globe"), size: 17)
          .padding(.trailing, 10)
        SettingsRowText(title: record.domain, subtitle: record.kinds.sorted().joined(separator: ", "))
        Spacer(minLength: 8)
        if selected { Image(systemName: "checkmark").foregroundColor(theme.accent) }
      }
      .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
      .padding(.vertical, 7)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(theme.accent.opacity(selected ? 0.12 : hovered ? 0.06 : 0))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .cmdHover { hovering in
      guard hoverEnabled else { return }
      hovered = hovering
    }
  }
}

/// Old `WorkspaceWithDataStoreCell`: icon, title (primary when selected or hovered), " – default" for the default
/// profile, 200 × 32.
private struct ProfileCell: View {
  let icon: IconSpec
  let title: String
  let isDefault: Bool
  let selected: Bool
  let select: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: select) {
      HStack(spacing: 5) {
        IconGlyph(icon: icon, font: .system(size: 13), size: 18)
        HStack(spacing: 0) {
          Text(title)
            .foregroundColor(selected || hovering ? .primary : .secondary)
          if isDefault { Text(" – default").foregroundColor(.secondary) }
        }
        .font(.body.weight(.medium))
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.vertical, 8)
      .padding(.horizontal, 10)
      .frame(width: 200, height: 32)
      .smoothCornerRadius(6)
      .contentShape(Rectangle())
      .cmdHover { hovering = $0 }
    }
    .buttonStyle(.plain)
  }
}
