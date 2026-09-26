import DewCore
import SwiftUI

/// What the site-settings screens need from the app: the preference rows and the engine for content settings.
@MainActor
struct SitePreferencesHost {
  var store: any SitePreferenceStore
  var engine: (any BrowserEngine)?
}

extension CommandSystem {
  /// Page settings popover (title-bar / tab context menu "Settings for <domain>…"), 350 wide.
  func sitePreferencesPopover(host: String?, isSideTab: Bool = false, isShared: Bool = false) -> some View {
    Group {
      if let sites = sitePreferences {
        SitePreferencesView(editor: SitePreferenceEditor(host: host, store: sites.store, engine: sites.engine), workspaces: env.context.workspaces,
                            showsWebsiteData: true, env: env)
          .tint(isSideTab ? CommandTheme(nil).accentAlt : isShared ? .collaboration : nil)
          .frame(width: 350)
      }
    }
    .environment(\.commandEnvironment, env)
    .environment(\.commandImageCache, imageCache)
  }
}

/// Old `PagePreferencesView`: title + Reset, Preferences (Dew Ad Blocker, Zoom), Permissions (Location,
/// Notifications, Camera, Microphone, Auto-Play), Compatibility ("Load page as"), External links (Add to workspace,
/// Open in mini-window) and, in the popover, Website data.
struct SitePreferencesView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let editor: SitePreferenceEditor
  let workspaces: [WorkspaceSummary]
  var showsWebsiteData = false
  var env: CommandEnvironment?
  @State private var resetHovered = false

  var body: some View {
    VStack(spacing: 10) {
      HStack(alignment: .top, spacing: 6) {
        if let host = editor.host, let url = URL(string: "https://\(host)") {
          IconGlyph(icon: .favicon(page: url, fallback: "globe"), size: 15)
        }
        Text(editor.title).font(.system(size: 13, weight: .semibold))
        Spacer()
        Button { editor.reset() } label: { Text("Reset").font(.callout).foregroundColor(.secondary) }
          .cmdHover { resetHovered = $0 }
          .buttonStyle(.simple(editor.canReset && resetHovered ? .mildDanger : .secondary, slim: true, disabled: !editor.canReset))
          .disabled(!editor.canReset)
      }
      .frame(maxWidth: .infinity)

      sectionTitle("Preferences")
      VStack(spacing: 10) {
        if ((env?.extensions as? ExtensionsSystem)?.model.settings.defaultAdBlocker ?? ExtensionDefaults.builtIn) == ExtensionDefaults.builtIn {
          row(icon: "hand.raised.fill", title: "Dew Ad Blocker") {
            Toggle("", isOn: Binding(get: { editor.adBlockOn }, set: { editor.setAdBlock($0) }))
              .toggleStyle(.switch)
              .controlSize(.small)
              .labelsHidden()
              .tint(theme.accent)
          }
        }
        row(icon: "plus.magnifyingglass", title: "Zoom") {
          Picker("", selection: Binding(get: { editor.zoomPercent }, set: { editor.setZoomPercent($0) })) {
            ForEach(5..<21) { size in Text("\(size * 10)%").tag(size * 10) }
          }
          .frame(width: 80)
        }
      }

      sectionTitle("Permissions")
      VStack(spacing: 10) {
        ForEach(SitePermissionKind.allCases, id: \.self) { kind in
          row(icon: kind.icon, title: kind.rawValue) {
            Picker("", selection: Binding(get: { editor.permission(kind) }, set: { editor.setPermission(kind, $0) })) {
              ForEach(kind.options, id: \.self) { Text($0.text).tag($0) }
            }
            .frame(width: 120)
          }
        }
      }

      sectionTitle("Compatibility")
      row(icon: "globe", title: "Load page as") {
        Picker("", selection: Binding(get: { editor.userAgent }, set: { editor.setUserAgent($0) })) {
          Text("Dew").tag(nil as String?)
          ForEach(SiteUserAgent.titles, id: \.self) { Text($0).tag($0 as String?) }
        }
        .pickerStyle(.menu)
        .frame(width: 120)
      }

      sectionTitle("External links")
      row(icon: "folder.fill", title: "Add to workspace") {
        Picker("", selection: Binding(get: { editor.openIn }, set: { editor.setOpenIn($0) })) {
          ForEach(workspaces.filter { !$0.isSpecial }) { workspace in
            Text(IconText.titleWithIcon(workspace)).tag(PagePreference.OpenInWorkspace.workspace(workspaceId: workspace.id.uuidString))
          }
          Text(workspaces.first(where: \.isSpecial).map { IconText.titleWithIcon($0) } ?? "Shared with me").tag(PagePreference.OpenInWorkspace.sharedWithMe)
        }
      }
      row(icon: "pip", title: "Open in mini-window") {
        Toggle("", isOn: Binding(get: { editor.popOutOn }, set: { editor.setPopOut($0) }))
          .toggleStyle(.switch)
          .scaleEffect(0.8, anchor: .trailing)
      }

      if showsWebsiteData, let host = editor.host {
        sectionTitle("Website data")
        HStack(spacing: 0) {
          Text("Cookies, cache & local storage").font(SettingsMetrics.titleFont)
          Spacer(minLength: 0)
          Button {
            Task { await env?.context.clearWebsiteData(domains: [host], workspaceID: nil) }
          } label: {
            Text("Clear").font(.callout).padding(.horizontal, 3)
          }
          .buttonStyle(.simple(theme.accent, slim: true))
        }
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
  }

  private func sectionTitle(_ title: String) -> some View {
    Text(title)
      .font(.system(size: 11, weight: .semibold))
      .foregroundColor(Color.primary.opacity(0.4))
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.top, 10)
  }

  /// A setting's name on the left, its control on the right (the settings redesign's rows, without the old icons).
  private func row<Control: View>(icon: String, title: String, @ViewBuilder control: () -> Control) -> some View {
    HStack(alignment: .center, spacing: 10) {
      Text(title).font(SettingsMetrics.titleFont)
      Spacer()
      control()
    }
    .frame(minHeight: 26)
  }
}

/// "All websites" list + the selected site's settings (Preferences › Websites).
struct SitePreferencesListView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let sites: SitePreferencesHost
  let env: CommandEnvironment
  /// The big "All websites" title over the list (the Website settings modal); Settings › Websites names the group instead.
  var showsTitle = true
  /// Selected host ("" = Default).
  @State private var selected: String?
  @State private var revision = 0

  private var hosts: [String] {
    _ = revision
    return sites.store.sitePreferences.compactMap(\.host)
  }

  var body: some View {
    HStack(alignment: .top) {
      VStack(alignment: .leading, spacing: 4) {
        if showsTitle {
          Text("All websites").font(.title2).fontWeight(.semibold).padding(10)
        } else {
          // Settings › Websites: "Default", the settings every site starts from, first.
          rowView("")
          Divider().opacity(0.5).padding(.vertical, 2)
        }
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(hosts, id: \.self) { host in rowView(host) }
          }
        }
        .frame(maxHeight: 450)
        Spacer()
        if showsTitle {
          VStack(spacing: 0) {
            Divider().opacity(0.5).padding(.horizontal, -10)
            rowView("").padding(.top, 10)
          }
        }
      }
      .frame(width: 150)
      .padding(10)
      .background(theme.background.highlighted(.low).opacity(0.5))

      if let selected {
        ScrollView {
          SitePreferencesView(editor: SitePreferenceEditor(host: selected.isEmpty ? nil : selected, store: SitePreferenceStoreObserver(sites.store) { revision += 1 },
                                                           engine: sites.engine),
                              workspaces: env.context.workspaces, env: env)
            .padding(10)
        }
        .id(selected)
      } else {
        Spacer()
      }
    }
    .onAppear {
      if selected == nil { selected = hosts.first ?? "" }
    }
  }

  private func rowView(_ host: String) -> some View {
    SitePreferenceRow(host: host, selected: selected == host) { selected = host }
  }
}

private struct SitePreferenceRow: View {
  @Environment(Palette.self) private var palette: Palette?
  let host: String
  let selected: Bool
  let select: () -> Void
  @State private var hovered = false

  var body: some View {
    let name = host.isEmpty ? "Default" : host
    HStack(spacing: 10) {
      if !host.isEmpty, let url = URL(string: "https://\(host)") {
        IconGlyph(icon: .favicon(page: url, fallback: "globe"), size: 15).frame(width: 15, alignment: .leading)
      } else {
        Image(systemName: "globe").frame(width: 15, height: 15)
      }
      Text(name).font(SettingsMetrics.titleFont).lineLimit(1).foregroundColor(selected ? .primary : .secondary).help(name)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(10)
    .background(CommandTheme(palette).accent.opacity(selected ? 0.16 : hovered ? 0.08 : 0))
    .smoothCornerRadius(5)
    .padding(.vertical, 2)
    .contentShape(Rectangle())
    .onTapGesture(perform: select)
    .cmdHover { hovered = $0 }
  }
}

/// Forwards to a store and reports edits (the list refreshes when rows appear/disappear).
@MainActor
private final class SitePreferenceStoreObserver: SitePreferenceStore {
  let base: any SitePreferenceStore
  let changed: () -> Void
  init(_ base: any SitePreferenceStore, changed: @escaping () -> Void) { self.base = base; self.changed = changed }
  var defaultPreference: PagePreference { base.defaultPreference }
  var sitePreferences: [PagePreference] { base.sitePreferences }
  func add(_ preference: PagePreference) { base.add(preference) }
  func remove(_ preference: PagePreference) { base.remove(preference) }
  func didChange(_ preference: PagePreference?) {
    base.didChange(preference)
    changed()
  }
}

/// `.preferencesList` modal ("Website settings", 548 wide at 0.2·H).
struct SitePreferencesModalView: View {
  @Environment(Palette.self) private var palette: Palette?
  let sites: SitePreferencesHost
  let env: CommandEnvironment

  var body: some View {
    SitePreferencesListView(sites: sites, env: env)
      .fixedSize(horizontal: false, vertical: true)
      .background(CommandTheme(palette).background)
      .smoothCornerRadius(8)
      .panelOverlay(showOverlay: true)
  }
}
