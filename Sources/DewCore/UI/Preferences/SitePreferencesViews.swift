import SwiftUI

// MARK: - Websites tab

/// Settings › Websites (settings redesign, 2026-10-30): what applies everywhere (the ad blocker, notifications, third-party
/// cookies, the last two were in Advanced; sign-in prompts with FedCM), then each website's own settings with the "Default" every site starts
/// from, and "Website data ›", which opens the data list in place (was the second half of a "Settings and Permissions
/// | Data" switch).
struct WebsitePreferencesView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  let section: PreferencesCategory.WebsiteSection
  let sites: SitePreferencesHost?
  /// Switches the window's tab (the data sub-page is `.websiteSettings(.manageWebsiteData)`, so the tab bar's Websites
  /// brings the settings back).
  let navigate: (PreferencesCategory) -> Void
  @State private var revision = 0
  @Environment(\.settingsSheets) private var sheets

  private var defaultsProvider: (any ExtensionDefaultsProviding)? { env.extensions as? any ExtensionDefaultsProviding }

  var body: some View {
    switch section {
    case .settings: settings
    case .manageWebsiteData:
      VStack(alignment: .leading, spacing: 8) {
        SettingsBackLink("Websites", id: "preferences.websites.settings") { navigate(.websiteSettings(.settings)) }
        WebsiteDataManagerView(env: env)
      }
      .frame(height: SettingsMetrics.pageHeight, alignment: .top)
    }
  }

  /// The workspace-notification choices as Settings words (the model's titles carry "(default)").
  static func workspacesTitle(_ setting: WebNotificationSetting) -> String {
    switch setting {
    case .all: return "Every workspace"
    case .currentWorkspace: return "The one you're in"
    case .none: return "None"
    }
  }

  private var settings: some View {
    let ctx = env.context
    return SettingsPage(id: "websites") {
      SettingsGroup("Across all websites") {
        SettingsToggle("Fit pages that are slightly too wide", id: "Fit pages that are slightly too wide",
                       isOn: Binding(get: { _ = revision; return ctx.boolPreference(.automaticPageWidthFit) }, set: { value in
                         ctx.setBoolPreference(.automaticPageWidthFit, value)
                         revision += 1
                       }))
        .settingsSearchAnchor(title: "Fit pages that are slightly too wide")
        if let provider = defaultsProvider {
          // Didn't install (offline, the store or Chrome said no): the pick stays, and the row says so, with Try again.
          let current = provider.currentAdBlocker
          let blocking = provider.adBlockerChoices.first { $0.id == current && $0.isExtension }?.title
          SettingsDefaultPicker("Ad blocker", subtitle: "Blocks ads and trackers. Turn it off for one site from its popup.",
                                install: provider.defaultInstall(.adBlocker),
                                meanwhile: blocking.map { "\($0) blocks ads until it's in." } ?? "Ads show until it's in.",
                                id: "websites.adBlocker",
                                selection: Binding(get: { _ = revision; return provider.currentAdBlocker }, set: { provider.setDefaultAdBlocker($0); revision += 1 }),
                                choices: provider.adBlockerChoices.map { DewChoice($0.title, $0.id) }) {
            provider.retryDefaultInstall(.adBlocker)
            revision += 1
          }
        }
        SettingsPicker("Notifications from workspaces", subtitle: "Every workspace, only the one you're in, or none. Each website still asks first.",
                       selection: Binding(get: { _ = revision; return ctx.notificationSetting }, set: { ctx.notificationSetting = $0; revision += 1 }),
                       choices: WebNotificationSetting.allCases.map { DewChoice(Self.workspacesTitle($0), $0) })
        .uiAnchor("settings.notifications")
        SettingsToggle("Third-party cookies", subtitle: "Some sites need them, like Microsoft Teams.",
                       isOn: Binding(get: { _ = revision; return ctx.boolPreference(.allowThirdPartyCookies) }, set: { value in
                         // Applies at once (Chrome's cookie_controls_mode is live): no restart to ask for.
                         ctx.setBoolPreference(.allowThirdPartyCookies, value)
                         revision += 1
                       }))
          .uiAnchor("settings.third-party-cookies")
        // FedCM's own prompts (One Tap): only on an engine with FedCM (patch 0055). Applies at once.
        if ctx.showsSignInPrompts {
          SettingsToggle("Sign-in prompts", subtitle: "Sites can offer to sign you in with Google.",
                         isOn: Binding(get: { _ = revision; return ctx.boolPreference(.allowSignInPrompts) }, set: { value in
                           ctx.setBoolPreference(.allowSignInPrompts, value)
                           revision += 1
                         }))
            .uiAnchor("settings.sign-in-prompts")
        }
      }
      SettingsGroup("Each website") {
        if let sites {
          SitePreferencesListView(sites: sites, env: env, initialSelection: .defaultRow, showsTitle: false)
            .frame(height: 300)
        } else {
          SettingsRow("Website settings aren't in this build.")
        }
        SettingsLinkRow("Website data", subtitle: "See and clear the cookies and storage websites keep on this Mac.", id: "websites.data") {
          navigate(.websiteSettings(.manageWebsiteData))
        }
      }
    }
  }
}

extension PreferencesCategory.WebsiteSection {
  var title: String {
    switch self {
    case .settings: return "Settings and Permissions"
    case .manageWebsiteData: return "Data"
    }
  }
}

/// Old `PagePreferencesView`: title + Reset, Preferences (the ad blocker's popup, Zoom), Permissions (Location,
/// Notifications, Camera, Microphone, Auto-Play), Compatibility ("Load page as") and, in the popover, Website data. A
/// site's "Add to workspace" and "Open in mini-window" went to Preferences › External links (the rules, the preview
/// mode; 2026-10-29).
public struct SitePreferencesView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let editor: SitePreferenceEditor
  var showsWebsiteData = false
  var env: CommandEnvironment?
  /// The page the popover is about (the site menu): its site's page tweaks show, and "Hide something" points at it.
  var tabID: UUID?
  @State private var resetHovered = false
  @State private var confirmingWebsiteDataClear = false
  @State private var clearedWebsiteData = false
  @State private var clearingWebsiteData = false
  @State private var websiteDataClearProblem: String?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dewPopoverClose) private var closePopover

  /// A page's Chromium profile as the Settings profile `clearWebsiteData` takes: `.some(nil)` for Personal's (shared),
  /// nil for none it can clear.
  static func profileID(of profile: ProfileKind) -> UUID?? {
    switch profile {
    case .shared: return .some(nil)
    case .isolated(let id): return UUID(uuidString: id).map { .some($0) }
    case .incognito: return nil
    }
  }

  public init(editor: SitePreferenceEditor, showsWebsiteData: Bool = false, env: CommandEnvironment? = nil, tabID: UUID? = nil) {
    self.editor = editor
    self.showsWebsiteData = showsWebsiteData
    self.env = env
    self.tabID = tabID
  }

  public var body: some View {
    VStack(spacing: 10) {
      HStack(alignment: .top, spacing: 6) {
        if let host = editor.host, let url = URL(string: "https://\(host)") {
          // A private page's site isn't sent to Google's favicon service.
          IconGlyph(icon: editor.isPrivate ? .symbol("globe") : .favicon(page: url, fallback: "globe"), size: 15)
        }
        Text(editor.title).font(.system(size: 13, weight: .semibold))
        Spacer()
        Button { editor.reset() } label: { Text("Reset").font(.callout).foregroundColor(.secondary) }
          .cmdHover { resetHovered = $0 }
          .buttonStyle(.simple(editor.canReset && resetHovered ? .mildDanger : .secondary, slim: true, disabled: !editor.canReset))
          .disabled(!editor.canReset)
      }
      .frame(maxWidth: .infinity)

      if !editor.isPrivate, let host = editor.host, let suggestions = env?.suggestions {
        SiteSuggestionCard(suggestions: suggestions, site: SiteMatching.site(of: host)) { dismiss() }
      }

      sectionTitle("Preferences")
      VStack(spacing: 10) {
        // The ad blocker is an extension (uBlock Origin Lite, Dew's): its popup turns it off for this site.
        if tabID != nil, let provider = env?.extensions as? any ExtensionDefaultsProviding,
           let blocker = provider.adBlockerChoices.first(where: { $0.id == provider.currentAdBlocker && $0.isExtension }) {
          row(icon: "hand.raised.fill", title: "Ad blocker on this site") {
            Button {
              if let closePopover { closePopover() } else { dismiss() }
              env?.extensions?.toggleExtensionPopup(blocker.id)
            } label: {
              Text(blocker.title).font(.callout).padding(.horizontal, 3)
            }
            .buttonStyle(.simple(theme.accent, slim: true))
            .accessibilityLabel("Ad blocker on this site")
            .e2eFrame("sitePreferences.adBlocker")
          }
        }
        row(icon: "plus.magnifyingglass", title: "Zoom") {
          DewPopUpPicker("Zoom", selection: Binding(get: { editor.zoomPercent }, set: { editor.setZoomPercent($0) }),
                         choices: (5..<21).map { DewChoice("\($0 * 10)%", $0 * 10) })
          .frame(width: 80)
        }
      }

      sectionTitle("Permissions")
      VStack(spacing: 10) {
        ForEach(SitePermissionKind.allCases, id: \.self) { kind in
          row(icon: kind.icon, title: kind.rawValue) {
            DewPopUpPicker(kind.rawValue, selection: Binding(get: { editor.permission(kind) }, set: { editor.setPermission(kind, $0) }),
                           choices: kind.options.map { DewChoice($0.text, $0) })
            .frame(width: 120)
          }
        }
      }

      sectionTitle("Compatibility")
      row(icon: "globe", title: "Load page as") {
        DewPopUpPicker("Load page as", selection: Binding(get: { editor.userAgent }, set: { editor.setUserAgent($0) }),
                       choices: [DewChoice("Dew", nil)] + SiteUserAgent.titles.map { DewChoice($0, $0 as String?) })
        .frame(width: 120)
      }
      if showsThirdPartyCookies {
        thirdPartyCookiesControls
      }

      if let tabID, let host = editor.host, let library = env?.context.tweakLibrary {
        tweaksSection(library: library, host: host, tabID: tabID)
      }

      if showsWebsiteData, let site = editor.websiteDataSite, let profile = editor.websiteDataProfile, let profileID = Self.profileID(of: profile) {
        sectionTitle("Website data")
        websiteDataControls(site: site, profileID: profileID)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
  }

  /// Third-party cookies on this site (pending patch 0054; 2026-11-27): only while they're
  /// blocked everywhere, on an engine that can allow them on one site.
  private var showsThirdPartyCookies: Bool {
    editor.supportsThirdPartyCookies && env?.context.boolPreference(.allowThirdPartyCookies) != true
  }

  /// "Third-party cookies [Blocked / Allowed]", then a line per embedded site a login pop-up let use its cookies here.
  @ViewBuilder private var thirdPartyCookiesControls: some View {
    row(icon: "eye.slash", title: "Third-party cookies") {
      DewPopUpPicker("Third-party cookies", selection: Binding(get: { editor.thirdPartyCookiesAllowed },
                                                               set: { editor.setThirdPartyCookiesAllowed($0) }),
                     choices: [DewChoice("Blocked", false), DewChoice("Allowed", true)])
      .frame(width: 120)
      .e2eFrame("sitePreferences.thirdPartyCookies")
    }
    ForEach(editor.storageAccessGrants, id: \.site) { grant in
      HStack(alignment: .center, spacing: 8) {
        Text(SitePreferenceEditor.grantLine(grant))
          .font(SettingsMetrics.subtitleFont)
          .foregroundColor(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button { editor.removeStorageAccessGrant(grant) } label: { Text("Remove").font(.callout) }
          .buttonStyle(.simple(.secondary, slim: true))
          .accessibilityLabel("Remove \(URL(string: grant.site)?.host() ?? grant.site)")
          .e2eFrame("sitePreferences.storageAccessGrant.remove")
      }
      .e2eFrame("sitePreferences.storageAccessGrant")
    }
  }

  @ViewBuilder private func websiteDataControls(site: String, profileID: UUID?) -> some View {
    if confirmingWebsiteDataClear {
      Text("Clearing data for \(site) may sign you out of other subdomains and services in this browser profile.")
        .font(SettingsMetrics.subtitleFont)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 8) {
        Button("Cancel") { confirmingWebsiteDataClear = false }
          .buttonStyle(.simple(.secondary, slim: true))
          .e2eFrame("sitePreferences.clearData.cancel")
        Button("Clear data", role: .destructive) {
          confirmingWebsiteDataClear = false
          clearWebsiteData(site: site, profileID: profileID)
        }
        .buttonStyle(.simple(.mildDanger, slim: true))
        .e2eFrame("sitePreferences.clearData.confirm")
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
    } else {
      let asksFirst = site != editor.host
      let actionTitle = asksFirst ? "Clear data for \(site)" : "Clear site data"
      Button {
        guard !clearedWebsiteData, !clearingWebsiteData else { return }
        if asksFirst {
          confirmingWebsiteDataClear = true
        } else {
          clearWebsiteData(site: site, profileID: profileID)
        }
      } label: {
        Text(clearingWebsiteData ? "Clearing…" : clearedWebsiteData ? "Cleared" : actionTitle)
          .font(.callout)
          .padding(.horizontal, 3)
      }
      .buttonStyle(.simple(theme.accent, slim: true, disabled: clearedWebsiteData || clearingWebsiteData))
      .e2eFrame("sitePreferences.clearData.action")
      .frame(maxWidth: .infinity, alignment: .trailing)
    }
    if let websiteDataClearProblem {
      Text(websiteDataClearProblem).font(SettingsMetrics.subtitleFont).foregroundColor(.secondary)
    }
  }

  private func clearWebsiteData(site: String, profileID: UUID?) {
    guard !clearedWebsiteData, !clearingWebsiteData, let env else { return }
    clearingWebsiteData = true
    websiteDataClearProblem = nil
    Task {
      let result = await env.context.clearWebsiteData(domains: [site], profileID: profileID)
      clearingWebsiteData = false
      switch result {
      case .cleared: clearedWebsiteData = true
      case .partial: websiteDataClearProblem = "Cookies were cleared. Some other website data may still be stored."
      case .failed: websiteDataClearProblem = "Dew couldn't finish clearing this website's data."
      }
    }
  }

  /// The site's page tweaks: "2 tweaks on youtube.com", each with its switch and, once it
  /// found nothing on a page here, "Stopped working"; then "Hide something", pointing at the page.
  @ViewBuilder private func tweaksSection(library: BrowserLibrary, host: String, tabID: UUID) -> some View {
    if editor.isPrivate {
      // None runs on a private page, and Hide This isn't for one: the account's tweaks aren't listed with switches here.
      sectionTitle("Tweaks")
      Text("Tweaks are off in incognito").font(SettingsMetrics.titleFont).foregroundColor(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("sitePreferences.tweaks.incognito")
        .e2eFrame("sitePreferences.tweaks.incognito")
    } else {
      siteTweaks(library: library, host: host, tabID: tabID)
    }
  }

  @ViewBuilder private func siteTweaks(library: BrowserLibrary, host: String, tabID: UUID) -> some View {
    let tweaks = library.pageTweaks(forHost: host)
    let site = TweakCheck.site(host) ?? host
    sectionTitle(tweaks.isEmpty ? "Tweaks" : "\(tweaks.count) \("tweak".pluralize(count: tweaks.count)) on \(site)")
    VStack(spacing: 10) {
      ForEach(tweaks) { tweak in
        HStack(spacing: 8) {
          Text(tweak.recipe.emoji).frame(width: 16)
          VStack(alignment: .leading, spacing: 1) {
            Text(tweak.recipe.name).font(SettingsMetrics.titleFont).lineLimit(1)
            if let note = TweaksPreferencesView.troubleNote(library, tweak) {
              Text(note).font(.system(size: 11)).foregroundColor(.secondary)
                .accessibilityIdentifier("sitePreferences.tweak.stopped.\(tweak.id.uuidString)")
            }
          }
          Spacer(minLength: 0)
          Toggle("", isOn: Binding(get: { library.tweakShowsOn(tweak) }, set: { library.setTweak(tweak.id, on: $0) }))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .tint(theme.accent)
            .disabled(library.tweaksAllOff)
            .accessibilityLabel(tweak.recipe.name)
            .accessibilityIdentifier("sitePreferences.tweak.\(tweak.id.uuidString)")
            .e2eFrame("sitePreferences.tweak.\(tweak.id.uuidString)")
        }
      }
      HStack(spacing: 0) {
        if library.tweaksAllOff && !tweaks.isEmpty {
          Text("All tweaks are off").font(SettingsMetrics.titleFont).foregroundColor(.secondary)
        }
        Spacer(minLength: 0)
        Button {
          // In Dew's own popover `dismiss` is the presenting view's (`dewPopoverClose`).
          if let closePopover { closePopover() } else { dismiss() }
          env?.context.startHidePick(tabID)
        } label: {
          Text("Hide something").font(.callout).padding(.horizontal, 3)
        }
        .buttonStyle(.simple(theme.accent, slim: true))
        .accessibilityIdentifier("sitePreferences.hideSomething")
        .e2eFrame("sitePreferences.hideSomething")
      }
    }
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
      // Each control carries the row's title for VoiceOver; the Text beside it shows it.
      control().labelsHidden()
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
  /// Preferences › Websites opens on "Default"; the Website settings modal on the first site.
  var initialSelection: InitialSelection = .firstSite
  /// The big "All websites" title over the list (the Website settings modal); Settings › Websites names the group instead.
  var showsTitle = true
  /// Selected host ("" = Default).
  @State private var selected: String?
  @State private var revision = 0
  /// The selected site whose row went away, and where it was in the list.
  @State private var kept: (host: String, index: Int)?

  enum InitialSelection { case firstSite, defaultRow }

  private var hosts: [String] {
    _ = revision
    return sites.listedHosts(thirdPartyCookiesBlockedEverywhere: !env.context.boolPreference(.allowThirdPartyCookies))
  }

  private var listedHosts: [String] { Self.listedHosts(hosts, kept: kept, selected: selected) }

  /// `hosts`, with the selected site kept in its place once its row went away (also when an edit adds it back, at the end).
  static func listedHosts(_ hosts: [String], kept: (host: String, index: Int)?, selected: String?) -> [String] {
    guard let kept, kept.host == selected else { return hosts }
    var listed = hosts.filter { $0 != kept.host }
    listed.insert(kept.host, at: min(kept.index, listed.count))
    return listed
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
            ForEach(listedHosts, id: \.self) { host in rowView(host) }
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
                              env: env)
            .padding(.vertical, 4)
        }
        .id(selected)
      } else {
        Spacer()
      }
    }
    .onAppear {
      if selected == nil { selected = initialSelection == .defaultRow ? "" : hosts.first ?? "" }
    }
    // The selected site's row going away (back to the default: Reset, or an edit that matches it again; removed by sync)
    // keeps it listed, lit, where it was while it's selected: the pane goes on editing that site.
    .onChange(of: hosts) { old, new in
      guard let selected, !selected.isEmpty, !new.contains(selected) else { return }
      if kept?.host != selected, let index = old.firstIndex(of: selected) { kept = (selected, index) }
    }
    .onChange(of: selected) { _, selected in
      if kept?.host != selected { kept = nil }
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
    // Old `cleanedHost`: "www." dropped.
    let name = host.isEmpty ? "Default" : PagePreference.normalizedHost(host) ?? host
    HStack(spacing: 10) {
      if !host.isEmpty, let url = URL(string: "https://\(host)") {
        IconGlyph(icon: .favicon(page: url, fallback: "globe"), size: 15).frame(width: 15, alignment: .leading)
      } else {
        Image(systemName: "globe").frame(width: 15, height: 15)
      }
      Text(name).font(SettingsMetrics.titleFont).lineLimit(1).foregroundColor(selected ? .primary : .secondary)
        .dewToolTipReveal(name, font: SettingsMetrics.titleFont, side: .trailing)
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
  func row(forEditing current: PagePreference, host: String) -> PagePreference { base.row(forEditing: current, host: host) }
  func didChange(_ preference: PagePreference?) {
    base.didChange(preference)
    changed()
  }
}

/// `.preferencesList` modal ("Website settings", 548 wide at 0.2·H).
public struct SitePreferencesModalView: View {
  @Environment(Palette.self) private var palette: Palette?
  let sites: SitePreferencesHost
  let env: CommandEnvironment

  public init(sites: SitePreferencesHost, env: CommandEnvironment) {
    self.sites = sites
    self.env = env
  }

  public var body: some View {
    SitePreferencesListView(sites: sites, env: env)
      .fixedSize(horizontal: false, vertical: true)
      .background(CommandTheme(palette).background)
      .smoothCornerRadius(SettingsMetrics.sheetRadius)
      .panelOverlay(showOverlay: true, cornerRadius: SettingsMetrics.sheetRadius)
  }
}

/// The site menu's suggestion (`Suggestions`): the one Dew offers for this site, on top, with
/// its button, Not now and Never suggest this. Nothing when there's none.
struct SiteSuggestionCard: View {
  let suggestions: Suggestions
  let site: String
  /// Closes the menu once it's taken.
  let close: () -> Void
  @Environment(Palette.self) private var palette: Palette?
  /// Worked out as the menu opens (an empty view never appears, so `onAppear` can't be where it's found).
  @State private var suggestion: Suggestion?

  init(suggestions: Suggestions, site: String, close: @escaping () -> Void) {
    self.suggestions = suggestions
    self.site = site
    self.close = close
    _suggestion = State(initialValue: suggestions.offer(at: .site(site)))
  }

  private func takeButton(_ suggestion: Suggestion) -> some View {
    Button(suggestion.actionTitle) {
      suggestions.take(suggestion)
      close()
    }
    .buttonStyle(.simple(CommandTheme(palette).accent, slim: true))
    .accessibilityIdentifier("sitePreferences.suggestion.take")
    .e2eFrame("sitePreferences.suggestion.take")
  }

  private func notNowButton(_ suggestion: Suggestion) -> some View {
    Button("Not now") {
      suggestions.dismiss(suggestion)
      self.suggestion = nil
    }
    .buttonStyle(.simple(.secondary, slim: true))
    .accessibilityIdentifier("sitePreferences.suggestion.notNow")
    .e2eFrame("sitePreferences.suggestion.notNow")
  }

  var body: some View {
    Group {
      if let suggestion {
        VStack(alignment: .leading, spacing: 8) {
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: suggestion.icon).foregroundColor(CommandTheme(palette).accent).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
              Text(verbatim: suggestion.title).font(SettingsMetrics.titleFont).fixedSize(horizontal: false, vertical: true)
              if let detail = suggestion.detail {
                Text(verbatim: detail).font(SettingsMetrics.subtitleFont).foregroundColor(SettingsMetrics.secondaryText)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
            Spacer(minLength: 0)
          }
          // Its action and Not now on one row when they fit the menu's 350 pt, else one above the other (a long
          // workspace name in "Always open in …"), Never suggest this under them.
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
              takeButton(suggestion).fixedSize()
              notNowButton(suggestion).fixedSize()
              Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 6) {
              takeButton(suggestion).lineLimit(1).truncationMode(.middle)
              notNowButton(suggestion).fixedSize()
            }
          }
          .padding(.leading, 24)
          Button("Never suggest this") {
            suggestions.never(suggestion)
            self.suggestion = nil
          }
          .buttonStyle(.link)
          .font(.caption)
          .padding(.leading, 24)
          .accessibilityIdentifier("sitePreferences.suggestion.never")
          .e2eFrame("sitePreferences.suggestion.never")
        }
        .padding(10)
        .background(Color.primary.opacity(0.05))
        .smoothCornerRadius(8)
        .e2eFrame("sitePreferences.suggestion")
        .onAppear { suggestions.shownInSiteMenu(suggestion) }
      }
    }
  }
}
