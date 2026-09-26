import DewCore
import SwiftUI

/// "Dew Preferences": header with the red close button, the category tab bar and the selected tab (784 pt wide).
/// Customize, Shortcuts, Websites › Data and Advanced are implemented; tabs that need the Dew backend or the
/// extension runtime show a labelled placeholder.
struct PreferencesModalView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  var sites: SitePreferencesHost?
  var passwords: PasswordsSystem?
  @State private var selected: PreferencesCategory
  @State private var hovered: PreferencesCategory?

  init(env: CommandEnvironment, selected: PreferencesCategory?, sites: SitePreferencesHost? = nil, passwords: PasswordsSystem? = nil) {
    self.env = env
    self.sites = sites
    self.passwords = passwords
    _selected = State(initialValue: selected ?? .general)
  }

  var body: some View {
    VStack(spacing: 15) {
      HStack(spacing: 10) {
        PrefCloseButton { env.modals.dismiss() }
        Spacer()
        Text("Dew Preferences").font(.title3).fontWeight(.semibold)
        Spacer()
        Circle().frame(width: 12, height: 12).opacity(0)
      }
      .layoutPriority(-1)

      HStack(alignment: .top, spacing: 2) {
        ForEach(PreferencesCategory.allCases, id: \.name) { category in
          let isSelected = selected.isSameTab(as: category)
          Button { selected = category } label: {
            VStack(spacing: 3) {
              IconGlyph(icon: category.icon, color: isSelected ? theme.accent : Color.primary.opacity(0.8), font: .system(size: 21, weight: .medium),
                        size: nil)
                .frame(width: 70, height: 30)
              Text(category.name)
                .font(.system(size: 11, weight: .regular))
                .foregroundColor(isSelected ? theme.accent : Color.primary.opacity(0.8))
                .fixedSize(horizontal: true, vertical: true)
            }
            .padding(.top, 8)
            .padding(.bottom, 5)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .background(theme.accent.opacity(isSelected ? 0.08 : (hovered == category ? 0.05 : 0)))
          .smoothCornerRadius(8)
          .cmdHover { hovered = $0 ? category : nil }
        }
      }
      .layoutPriority(2)

      content
        .padding(.horizontal, horizontalPadding)
        .padding(.bottom, bottomPadding)
        .padding(.top, topPadding)
        .frame(maxHeight: selected == .general ? .infinity : 400, alignment: .top)
        .frame(width: 784)
    }
    .fixedSize(horizontal: true, vertical: true)
    .padding(15)
    .background(theme.background)
    .panelOverlay(showOverlay: true)
  }

  @ViewBuilder private var content: some View {
    switch selected {
    case .general: CustomizePreferencesView(env: env)
    case .shortcuts: ShortcutsRemappingView(env: env)
    case .advanced: AdvancedPreferencesView(env: env)
    case .websiteSettings: WebsitePreferencesView(env: env, section: selected, sites: sites)
    case .pagesAndLinks: PreferencesPlaceholder(text: "External links settings need Dew to be your default browser and aren't available in this build yet.")
    case .dewAgent: PreferencesPlaceholder(text: "Dew Agent needs the Dew backend and isn't available in this build yet.")
    case .account: PreferencesPlaceholder(text: "Your account needs the Dew backend and isn't available in this build yet.")
    case .profiles: PreferencesPlaceholder(text: "Profiles aren't available in this build yet.")
    case .passwordManager:
      if let passwords { passwords.managerView() } else { PreferencesPlaceholder(text: "The password manager isn't available in this build yet.") }
    }
  }

  private var horizontalPadding: CGFloat {
    switch selected {
    case .websiteSettings(.settings): return 0
    case .passwordManager: return 10
    default: return 20
    }
  }

  private var bottomPadding: CGFloat {
    switch selected {
    case .websiteSettings, .passwordManager: return 0
    default: return 10
    }
  }

  private var topPadding: CGFloat {
    switch selected {
    case .websiteSettings, .advanced, .shortcuts, .passwordManager: return 0
    default: return 15
    }
  }
}

/// Labelled placeholder for tabs that aren't ported.
struct PreferencesPlaceholder: View {
  let text: String
  var body: some View {
    VStack(spacing: 10) {
      Image(systemName: "hammer.fill").font(.system(size: 28)).foregroundColor(.secondary)
      Text(text).foregroundColor(.secondary).multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, minHeight: 200)
  }
}

// MARK: - Customize

/// Theme grid (4 columns) + Search Engine / Password Manager / Ad Blocker; clicking a value expands
/// its choices (3 columns) with "‹ Back".
struct CustomizePreferencesView: View {
  let env: CommandEnvironment
  /// Onboarding's "Your browser, your vibe" page leaves the theme to its own page (old `visiblePreferences(inSetUp:)`).
  var showsTheme = true
  @State private var editing: Kind?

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
      guard let extensions = env.extensions as? ExtensionsSystem else {
        return [Choice(id: "dew", icon: .symbol("key.icloud.fill"), title: "Dew Keychain",
                       help: "Dew uses Apple’s iCloud Keychain to safely store passwords across your devices.", selected: true) {}]
      }
      let current = extensions.currentPasswordManager
      return extensions.passwordManagerChoices.filter { $0.id != ExtensionDefaults.off }.map { choice in
        Choice(id: choice.id, icon: choice.icon, title: choice.title, help: choice.help, selected: choice.id == current) {
          extensions.setDefaultPasswordManager(choice.id)
        }
      }
    case .adBlocker:
      guard let extensions = env.extensions as? ExtensionsSystem else {
        return [Choice(id: "dew", icon: .symbol("shield.checkerboard"), title: "Dew Ad Blocker", selected: true) {}]
      }
      let current = extensions.currentAdBlocker
      return extensions.adBlockerChoices.map { choice in
        Choice(id: choice.id, icon: choice.icon, title: choice.title, help: choice.help, selected: choice.id == current) {
          extensions.setDefaultAdBlocker(choice.id)
        }
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      if showsTheme { grid(.colorScheme) }
      HStack(alignment: .top, spacing: 6) {
        ForEach(Kind.allCases.filter { $0 != .colorScheme && (editing == $0 || editing == nil || editing == .colorScheme) }, id: \.rawValue) { kind in
          grid(kind)
        }
      }
    }
    .animationWrapper(.easeInOut(duration: 0.2), value: editing)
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
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 150), alignment: .top), count: columns), alignment: .center, spacing: 10) {
        ForEach(shown) { choice in
          PrefGridTile(icon: choice.icon, title: choice.title, help: choice.help, selected: choice.selected) {
            choice.select()
            if kind != .colorScheme { editing = editing == kind ? nil : kind }
          }
        }
      }
      .padding(1)
      .smoothCornerRadius(5)
    }
  }
}

// MARK: - Advanced

struct AdvancedPreferencesView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  @State private var revision = 0

  private func pref(_ key: AppPreference) -> Binding<Bool> {
    Binding(get: { _ = revision; return env.context.boolPreference(key) }, set: { env.context.setBoolPreference(key, $0); revision += 1 })
  }

  var body: some View {
    let ctx = env.context
    let settings = env.settings
    let background = theme.background
    ZStack(alignment: .bottom) {
      ScrollView(.vertical, showsIndicators: false) {
        LazyVStack(alignment: .leading, spacing: 15, pinnedViews: .sectionHeaders) {
          Section {
            PrefToggleRow(icon: "wind.snow", title: "Allow Animations", subtitle: "Disable animations to make it faster!", isOn: pref(.enableAnimations))
            PrefToggleRow(icon: "bubble.middle.bottom", title: "Reduce informational hints", subtitle: "Show fewer notifications and shortcut hints",
                          isOn: pref(.reduceHints))
            PrefToggleRow(icon: "lock.rectangle.stack", title: "Auto-order locked pages",
                          subtitle: "Automatically keep your locked pages at the top of workspaces",
                          isOn: Binding(get: { _ = revision; return ctx.boolPreference(.orderedLockedTabList) }, set: { on in
                            if on {
                              env.modals.present(.sensitiveOperation(AlertCatalogue.lockedAtTheTop(context: ctx)))
                            } else {
                              ctx.setBoolPreference(.orderedLockedTabList, false)
                              revision += 1
                            }
                          }))
            PrefToggleRow(icon: "circle", title: "Blur Background behind the Lazy Search", subtitle: "To help you focus better on new tasks at hand",
                          isOn: Binding(get: { settings.settings.allowBlurBehindModals }, set: { settings.settings.allowBlurBehindModals = $0 }))
          } header: { PrefSectionHeader(title: "Experimental", background: background) }

          Section {
            PrefToggleRow(icon: "moon.zzz", title: "Automatic Page Suspension",
                          subtitle: "Unloads pages that haven't been used in a while to preserve your RAM.", isOn: pref(.enableAutomaticPageSuspension))
            PrefToggleRow(icon: "character.textbox", title: "Show website name in title bar", subtitle: "Hover to reveal full website address",
                          isOn: pref(.showUrlInTitleBar))
            PrefPickerRow(icon: "bell.circle.fill", title: "Notifications", subtitle: "From webpages",
                          selection: Binding(get: { _ = revision; return ctx.notificationSetting }, set: { ctx.notificationSetting = $0; revision += 1 })) {
              ForEach(WebNotificationSetting.allCases, id: \.self) { Text($0.title) }
            }
            PrefToggleRow(icon: "line.3.crossed.swirl.circle.fill", title: "Third-party cookies",
                          subtitle: "Necessary for certain websites like Microsoft Teams",
                          isOn: Binding(get: { _ = revision; return ctx.boolPreference(.allowThirdPartyCookies) }, set: { value in
                            ctx.setBoolPreference(.allowThirdPartyCookies, value)
                            env.modals.present(.modalAlert(AlertCatalogue.preferencesChanged(env: env, laterReturnsTo: .advanced), large: false))
                          }))
            PrefToggleRow(icon: "link", title: "Preview URL", subtitle: "Hover links to preview the URL", isOn: pref(.showLinksOnHover))
            PrefToggleRow(icon: "menubar.arrow.up.rectangle", title: "Always show top bar", subtitle: "Bring it back by moving your mouse to the top",
                          isOn: Binding(get: { _ = revision; return !ctx.boolPreference(.enableAutoHideTopbar) },
                                        set: { ctx.setBoolPreference(.enableAutoHideTopbar, !$0); revision += 1 }))
            PrefToggleRow(icon: "control", title: "Use control as override modifier",
                          subtitle: settings.settings.overrideModifier == .control
                            ? "⚠️ Don't forget to update keyboard shortcuts that use the control key." : "If the globe/fn key doesn't work for you.",
                          isOn: Binding(get: { settings.settings.overrideModifier == .control },
                                        set: { settings.settings.overrideModifier = $0 ? .control : .function }))
            PrefToggleRow(icon: "hand.wave.fill", title: "Quit protection (⌘Q)", subtitle: "Prevent accidental quitting.",
                          isOn: Binding(get: { !settings.settings.blockAccidentalQuitProtection },
                                        set: { settings.settings.blockAccidentalQuitProtection = !$0 }))
            PrefToggleRow(icon: "display", title: "High refresh rate (120 FPS)", subtitle: "Supported on ProMotion displays",
                          isOn: Binding(get: { _ = revision; return !ctx.boolPreference(.prefer60FPS) }, set: { value in
                            ctx.setBoolPreference(.prefer60FPS, !value)
                            env.modals.present(.modalAlert(AlertCatalogue.preferencesChanged(env: env, laterReturnsTo: nil), large: false))
                          }))
          } header: { PrefSectionHeader(title: "Advanced", background: background) }
        }
      }
      .padding(.bottom, 5)

      LinearGradient(colors: [background, background.opacity(0)], startPoint: .bottom, endPoint: .top)
        .frame(height: 20)
        .allowsHitTesting(false)
    }
  }
}

// MARK: - Websites

/// Websites tab: segmented "Settings and Permissions" | "Data" with a sliding pill; Data hosts the website data manager.
struct WebsitePreferencesView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  let sites: SitePreferencesHost?
  @State private var section: PreferencesCategory.WebsiteSection
  @Namespace private var pill

  init(env: CommandEnvironment, section: PreferencesCategory, sites: SitePreferencesHost?) {
    self.env = env
    self.sites = sites
    if case .websiteSettings(let initial) = section { _section = State(initialValue: initial) } else { _section = State(initialValue: .settings) }
  }

  var body: some View {
    VStack(spacing: 10) {
      HStack(spacing: 0) {
        ForEach([PreferencesCategory.WebsiteSection.settings, .manageWebsiteData], id: \.self) { item in
          Button { withAnimation(.fastSnap) { section = item } } label: {
            Text(item.title)
              .font(.headline).fontWeight(.medium)
              .foregroundColor(section == item ? theme.accent : Color.primary.opacity(0.8))
              .padding(.vertical, 6)
              .frame(maxWidth: .infinity)
              .background {
                if section == item {
                  theme.accent.opacity(0.1).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .matchedGeometryEffect(id: "pill", in: pill)
                }
              }
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, section == .settings ? 20 : 0)

      Group {
        switch section {
        case .settings:
          if let sites {
            SitePreferencesListView(sites: sites, env: env)
          } else {
            PreferencesPlaceholder(text: "Per-website settings and permissions aren't available in this build yet.")
          }
        case .manageWebsiteData:
          WebsiteDataManagerView(env: env)
        }
      }
      .frame(height: 365)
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
