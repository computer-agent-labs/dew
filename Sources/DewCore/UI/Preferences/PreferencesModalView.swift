import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Settings window (settings redesign, 2026-10-30): the red close button and
/// title, the 9 icon tabs, and the selected tab's page. Every page is the same height (`SettingsMetrics.pageHeight`)
/// and inset 20 pt a side, so switching tabs never resizes the sheet. Account uses the Dew backend
/// (`env.backend`).
public struct PreferencesModalView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  var sites: SitePreferencesHost?
  /// Settings › Passwords (the app's password manager).
  var passwords: (() -> AnyView)?
  /// Settings › Profiles (the app's `ProfilesPreferencesView`).
  var profiles: (() -> AnyView)?
  /// The sheet's surface (the app's Liquid Glass panel); nil, the theme colour.
  var surface: AnyView?
  /// General › Theme's pictures of each look (the setup's Look thumbnails), `width` wide; nil, flat swatches.
  var lookThumbnail: ((ColorSchemeSetting, CGFloat) -> AnyView)?
  /// General › Look's App icon cards (the app's icons and its Dock tile); nil, no row.
  var appIcons: AppIconChoices?
  @State private var selected: PreferencesCategory
  @State private var hovered: PreferencesCategory?

  public init(env: CommandEnvironment, selected: PreferencesCategory?, sites: SitePreferencesHost? = nil, passwords: (() -> AnyView)? = nil,
              profiles: (() -> AnyView)? = nil, surface: AnyView? = nil, lookThumbnail: ((ColorSchemeSetting, CGFloat) -> AnyView)? = nil,
              appIcons: AppIconChoices? = nil) {
    self.env = env
    self.surface = surface
    self.lookThumbnail = lookThumbnail
    self.appIcons = appIcons
    self.sites = sites
    self.passwords = passwords
    self.profiles = profiles
    // A tab this build leaves out (no AI, no password manager, no profiles, no tweaks yet) opens General instead.
    let wanted = selected ?? .general
    let missing = (wanted == .passwordManager && passwords == nil) || (wanted == .profiles && profiles == nil)
      || (wanted == .tweaks && env.context.tweakLibrary?.tweaks.isEmpty != false)
      || wanted == .dewAgent
    _selected = State(initialValue: missing ? .general : wanted)
  }

  public var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 10) {
        PrefCloseButton { env.modals.dismiss() }
        Spacer()
        Text("Dew Settings").font(.system(size: 15, weight: .semibold))
        Spacer()
        Circle().frame(width: 12, height: 12).opacity(0)
      }
      .layoutPriority(-1)

      // The tabs share the cards' width; tabs without content in this build are left out.
      HStack(alignment: .top, spacing: 4) {
        ForEach(PreferencesCategory.allCases.filter(isAvailable), id: \.name) { category in
          tabButton(category)
        }
      }
      .frame(width: 744)
      .layoutPriority(2)

      content
        .padding(.horizontal, 20)
        .frame(width: 784, height: SettingsMetrics.pageHeight, alignment: .top)
    }
    .fixedSize(horizontal: true, vertical: true)
    .padding(15)
    .background { if let surface { surface } else { theme.background } }
    .panelOverlay(showOverlay: true, cornerRadius: SettingsMetrics.sheetRadius)
    // For `dew ui state`, which can't read this view's state.
    .onAppear { env.modals.shownPreferencesCategory = selected }
    .onChange(of: selected) { _, now in env.modals.shownPreferencesCategory = now }
  }

  private func tabButton(_ category: PreferencesCategory) -> some View {
    let isSelected = selected.isSameTab(as: category)
    let color = isSelected ? theme.accent : Color.primary.opacity(0.75)
    return Button { selected = category } label: {
      VStack(spacing: 3) {
        IconGlyph(icon: category.icon, color: color, font: .system(size: 19, weight: .medium), size: nil)
          .frame(height: 26)
        Text(category.name)
          .font(.system(size: 11))
          .foregroundColor(color)
          .fixedSize(horizontal: true, vertical: true)
      }
      .frame(maxWidth: .infinity)
      .padding(.top, 7)
      .padding(.bottom, 5)
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .background(theme.accent.opacity(isSelected ? 0.1 : (hovered == category ? 0.05 : 0)))
    .smoothCornerRadius(8)
    .cmdHover { hovered = $0 ? category : nil }
    .accessibilityIdentifier("preferences.category.\(category.name)")
    .e2eFrame("preferences.category.\(category.name)")
  }

  /// Passwords and Profiles come from the app; a build (or test) without them has no tab for them. Tweaks shows once
  /// there's a tweak (nothing makes one from here), and stays while it's open.
  private func isAvailable(_ category: PreferencesCategory) -> Bool {
    switch category {
    case .passwordManager: return passwords != nil
    case .profiles: return profiles != nil
    case .tweaks: return selected == .tweaks || env.context.tweakLibrary?.tweaks.isEmpty == false
    // A build without AI has no AI tab.
    case .dewAgent: return false
    default: return true
    }
  }

  @ViewBuilder private var content: some View {
    switch selected {
    case .general: GeneralPreferencesView(env: env, lookThumbnail: lookThumbnail, appIcons: appIcons) { selected = $0 }
    case .siteSearch: SiteSearchPreferencesView(env: env) { selected = .general }
    // A build without AI has no AI tab: Advanced.
    case .dewAgent: AdvancedPreferencesView(env: env)
    case .pagesAndLinks: PagesAndLinksPreferencesView(env: env, sites: sites) { selected = $0 }
    case .websiteSettings(let section): WebsitePreferencesView(env: env, section: section, sites: sites) { selected = $0 }
    case .passwordManager:
      PasswordsPreferencesView(env: env) {
        if let passwords { passwords() } else { PreferencesPlaceholder(text: "The password manager isn't in this build.") }
      }
    case .profiles:
      if let profiles {
        ScrollView(.vertical, showsIndicators: false) { profiles() }
      } else {
        PreferencesPlaceholder(text: "Profiles aren't in this build.")
      }
    case .shortcuts: ShortcutsRemappingView(env: env)
    case .tweaks:
      if let library = env.context.tweakLibrary { TweaksPreferencesView(library: library) } else { PreferencesPlaceholder(text: "No tweaks yet.") }
    case .account: AccountPreferencesView(env: env)
    case .advanced: AdvancedPreferencesView(env: env)
    case .agentAccess: AgentAccessView(store: AgentGrantStore.current) { selected = .advanced }
    }
  }
}

/// Settings › Passwords: which password manager fills logins (was in Customize), over the saved passwords
/// (`PasswordManagerView`, from the app).
struct PasswordsPreferencesView<Manager: View>: View {
  let env: CommandEnvironment
  @ViewBuilder let manager: () -> Manager
  @State private var revision = 0

  private var defaultsProvider: (any ExtensionDefaultsProviding)? { env.extensions as? any ExtensionDefaultsProviding }

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
      let provider = defaultsProvider
      if provider != nil {
        SettingsGroup {
          if let provider {
            SettingsPicker("Password manager", subtitle: "Fills in and saves your logins, addresses and cards.",
                           selection: Binding(get: { _ = revision; return provider.currentPasswordManager },
                                              set: { provider.setDefaultPasswordManager($0); revision += 1 }),
                           choices: provider.passwordManagerChoices.filter { $0.id != ExtensionDefaults.off }.map { DewChoice($0.title, $0.id) })
          }
        }
      }
      manager()
        .frame(maxHeight: .infinity, alignment: .top)
    }
    .frame(height: SettingsMetrics.pageHeight, alignment: .top)
  }
}

/// Labelled placeholder for tabs that need the Dew backend.
struct PreferencesPlaceholder: View {
  let text: String
  var body: some View {
    SettingsPage {
      SettingsGroup { SettingsRow(text) }
    }
  }
}

// MARK: - Customize

/// Old `PersonalizationView`: Theme grid (4 columns), then Search Engine / Password Manager / Ad
/// Blocker side by side, each showing its current value; clicking a value expands its choices (3 columns, the others
/// hide) with "‹ Back"; clicking a choice picks it and collapses.
public struct CustomizePreferencesView: View {
  let env: CommandEnvironment
  /// Onboarding's "Your browser, your vibe" page leaves the theme to its own page (old `visiblePreferences(inSetUp:)`).
  var showsTheme = true
  @State private var editing: Kind?

  public init(env: CommandEnvironment, showsTheme: Bool = true) {
    self.env = env
    self.showsTheme = showsTheme
  }

  enum Kind: String, CaseIterable { case colorScheme, searchEngine, passwordManager, adBlocker
    var title: String {
      switch self {
      case .colorScheme: return "Theme"
      case .searchEngine: return "Search Engine"
      case .passwordManager: return "Password Manager"
      case .adBlocker: return "Ad Blocker"
      }
    }
  }

  private struct Choice: Identifiable {
    var id: String
    var icon: IconSpec
    var title: String
    var help: String?
    var selected: Bool
    var select: () -> Void
  }

  private var defaultsProvider: (any ExtensionDefaultsProviding)? { env.extensions as? any ExtensionDefaultsProviding }

  private func choices(_ kind: Kind) -> [Choice] {
    let ctx = env.context
    let settings = env.settings
    switch kind {
    case .colorScheme:
      return ColorSchemeSetting.allCases.map { scheme in
        Choice(id: scheme.rawValue, icon: .symbol(scheme.icon), title: scheme.title, help: scheme.subtitle, selected: ctx.colorScheme == scheme) {
          ctx.colorScheme = scheme
        }
      }
    case .searchEngine:
      return SearchEngine.allCases.filter(\.usableAsInitialDefault).map { engine in
        Choice(id: engine.rawValue, icon: engine.icon, title: engine.displayTitle, selected: settings.settings.preferredSearchEngine == engine) {
          settings.settings.preferredSearchEngine = engine
        }
      }
    case .passwordManager:
      guard let provider = defaultsProvider else {
        return [Choice(id: ExtensionDefaults.builtIn, icon: .symbol("key.icloud.fill"), title: "Dew Keychain",
                       help: "Dew uses Apple’s iCloud Keychain to safely store passwords across your devices.", selected: true) {}]
      }
      let current = provider.currentPasswordManager
      return provider.passwordManagerChoices.filter { $0.id != ExtensionDefaults.off }.map { choice in
        Choice(id: choice.id, icon: choice.icon, title: choice.title, help: choice.help, selected: choice.id == current) {
          provider.setDefaultPasswordManager(choice.id)
        }
      }
    case .adBlocker:
      guard let provider = defaultsProvider else {
        return [Choice(id: ExtensionDefaults.builtIn, icon: .symbol("shield.checkerboard"), title: "Dew Ad Blocker", selected: true) {}]
      }
      let current = provider.currentAdBlocker
      return provider.adBlockerChoices.map { choice in
        Choice(id: choice.id, icon: choice.icon, title: choice.title, help: choice.help, selected: choice.id == current) {
          provider.setDefaultAdBlocker(choice.id)
        }
      }
    }
  }

  public var body: some View {
    VStack(alignment: .leading) {
      VStack(alignment: .leading, spacing: 20) {
        if showsTheme {
          grid(.colorScheme)
        }
        HStack(alignment: .top, spacing: 6) {
          ForEach(Kind.allCases.filter { $0 != .colorScheme && (editing == $0 || editing == nil || editing == .colorScheme) }, id: \.rawValue) { kind in
            grid(kind)
          }
        }
      }
      .animationWrapper(.easeInOut(duration: 0.2), value: editing)
    }
  }

  private func grid(_ kind: Kind) -> some View {
    let all = choices(kind)
    let expanded = kind == .colorScheme || editing == kind
    let shown = expanded ? all : all.filter(\.selected)
    let columns = kind == .colorScheme ? 4 : editing == kind ? 3 : 1
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(kind.title).font(.title3).fontWeight(.medium)
        if editing == kind, kind != .colorScheme {
          Spacer()
          Button { editing = nil } label: {
            HStack {
              Image(systemName: "chevron.left").font(.body)
              Text("Back").font(.body)
            }
            .foregroundColor(.secondary)
          }
          .buttonStyle(.basic)
        }
      }
      // Old `GridSelectView(paddingCompact: true)`: 10 pt spacing, 1 pt inset, r5.
      VStack(spacing: 10) {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 150), alignment: .top), count: columns), alignment: .center, spacing: 10) {
          ForEach(shown) { choice in
            PrefGridTile(icon: choice.icon, title: choice.title, help: choice.help, selected: choice.selected) {
              choice.select()
              // Old `onSelect`: every grid toggles editing (Theme keeps the others visible).
              editing = editing == kind ? nil : kind
            }
          }
        }
        .padding(1)
        .smoothCornerRadius(5)
      }
    }
    .animationWrapper(.interactiveSpring().delay(editing == kind ? 0.2 : 0), value: editing == kind)
  }
}

// MARK: - Pages & Links

/// Settings › Pages & Links (settings redesign, 2026-10-30; was External links): links that come from other apps (the
/// mini-window preview, the preferred workspace, the "always open in" rules, the apps pages open without asking),
/// what hovering and clicking a link does (its address, Peek), and how locked pages sit. The rules need Dew to
/// receive links: while it isn't the default browser they're greyed, with a pointer to General.
struct PagesAndLinksPreferencesView: View {
  let env: CommandEnvironment
  let sites: SitePreferencesHost?
  let navigate: (PreferencesCategory) -> Void
  @State private var status: DefaultBrowserStatus
  @State private var editor: SitePreferenceEditor?
  @State private var revision = 0

  init(env: CommandEnvironment, sites: SitePreferencesHost?, navigate: @escaping (PreferencesCategory) -> Void) {
    self.env = env
    self.sites = sites
    self.navigate = navigate
    _status = State(initialValue: env.context.defaultBrowserStatus)
    _editor = State(initialValue: sites.map { SitePreferenceEditor(host: nil, store: $0.store, engine: $0.engine) })
  }

  var body: some View {
    let routes = status.routesLinksToDew
    let ctx = env.context
    SettingsPage(id: "pagesAndLinks") {
      SettingsGroup("Links from other apps") {
        if !status.isDew {
          SettingsLinkRow("Dew isn't your default browser",
                          subtitle: routes ? "Your link router sends links here, so these settings apply. Set it in General."
                                           : "Links from other apps skip these settings. Set it in General.",
                          id: "externalLinks.setDefault") { navigate(.general) }
        }
        SettingsPicker("Preview in the mini-window first", subtitle: "A link that skips it opens in its workspace, with a toast to move it.",
                       id: "Preview links in the mini-window first",
                       selection: Binding(get: { ctx.linkPreviewMode }, set: { ctx.linkPreviewMode = $0 }),
                       choices: LinkPreviewMode.allCases.map { DewChoice($0.title, $0) })
        .settingsUnavailable(!routes)
        SettingsPicker("Preferred workspace", subtitle: "Where links without a rule go.",
                       selection: Binding(get: { editor?.openIn ?? .sharedWithMe }, set: { editor?.setOpenIn($0) }),
                       // Not an incognito workspace, as for link rules (`LinkRulesSection.choices`): every link from other apps would land there.
                       // Quick too (pages without a home yet), as a workspace like the person's.
                       choices: ctx.workspaces.filter { (!$0.isSpecial || $0.isQuick) && !$0.isPrivate }.map {
                         DewChoice(IconText.titleWithIcon($0), PagePreference.OpenInWorkspace.workspace(workspaceId: $0.id.uuidString))
                       } + ctx.workspaces.filter { $0.isSpecial && !$0.isQuick }.prefix(1).map { DewChoice(IconText.titleWithIcon($0), .sharedWithMe) })
        .settingsUnavailable(!routes)
        LinkRulesSection(env: env)
          .settingsRowPadding()
          .settingsUnavailable(!routes)
        AppsOpenedWithoutAskingRows(env: env)
          .settingsRowPadding()
      }
      SettingsGroup("Hover and peek") {
        SettingsToggle("Show a link's address on hover", subtitle: "The address shows at the bottom of the page.", id: "Preview URL",
                       isOn: pref(.showLinksOnHover))
          .uiAnchor("settings.preview-links")
        SettingsToggle("Peek links from applets", subtitle: "Links to other sites show over the applet. ⌘-click opens them as a page.",
                       isOn: pref(.peekAppletLinks))
          .uiAnchor("settings.peek-applet-links")
        SettingsToggle("Peek links from locked pages", subtitle: "Links to other sites show over the locked page. ⌘-click opens them as a page.",
                       isOn: pref(.peekLockedPageLinks))
          .uiAnchor("settings.peek-locked-page-links")
      }
      // Only with Classic sidebar on: off, the Locked section keeps locked pages on top (`LockedSection`).
      if ctx.boolPreference(.classicSidebar) {
        SettingsGroup("Pages") {
          SettingsToggle("Keep locked pages on top", subtitle: "Locked pages stay at the top of their workspace.", id: "Auto-order locked pages",
                         isOn: Binding(get: { _ = revision; return ctx.boolPreference(.orderedLockedTabList) }, set: { on in
                           if on {
                             env.modals.present(.sensitiveOperation(AlertCatalogue.lockedAtTheTop(context: ctx)))
                           } else {
                             ctx.setBoolPreference(.orderedLockedTabList, false)
                             revision += 1
                           }
                         }))
            .uiAnchor("settings.locked-pages-first")
        }
      }
    }
    .onAppear { status = ctx.defaultBrowserStatus }
  }

  private func pref(_ key: AppPreference) -> Binding<Bool> {
    Binding(get: { _ = revision; return env.context.boolPreference(key) }, set: { env.context.setBoolPreference(key, $0); revision += 1 })
  }
}

/// Links pages open in other apps: the apps "Always allow opening <App>" was ticked for, opened without asking, each
/// with Remove (asked again next time).
struct AppsOpenedWithoutAskingRows: View {
  let env: CommandEnvironment
  @State private var apps: [String] = []

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      SettingsRowText(title: "Apps that open without asking",
                      subtitle: apps.isEmpty ? "None yet: tick “Always allow” when a page asks to open an app."
                                             : "Remove an app to be asked again.")
      ForEach(apps, id: \.self) { id in
        HStack(spacing: 8) {
          Image(nsImage: Self.icon(id))
            .resizable()
            .frame(width: 18, height: 18)
          Text(Self.name(id))
          Spacer()
          Button("Remove") {
            env.context.appsOpenedWithoutAsking.removeAll { $0 == id }
            apps = env.context.appsOpenedWithoutAsking
          }
          .accessibilityIdentifier("preferences.externalLinks.removeApp.\(id)")
          .e2eFrame("preferences.externalLinks.removeApp.\(id)")
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onAppear { apps = env.context.appsOpenedWithoutAsking }
  }

  private static func appURL(_ id: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }

  static func name(_ id: String) -> String {
    appURL(id).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
  }

  static func icon(_ id: String) -> NSImage {
    appURL(id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
  }
}
