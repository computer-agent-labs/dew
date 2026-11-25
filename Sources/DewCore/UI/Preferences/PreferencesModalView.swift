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
  /// A confirmation over Settings (`SettingsSheet.Kind.dialog`) in the app's alert look, given the button that closes
  /// it; nil (tests), the confirmation replaces Settings as other alerts do.
  var dialog: ((SensitiveOperation, _ close: @escaping @MainActor () -> Void) -> AnyView)?
  /// The app's sign-in card over Settings (`SettingsSheet.Kind.signIn`), given the close that ends it; nil (tests), Sign in
  /// replaces Settings as before.
  var signIn: ((_ close: @escaping @MainActor () -> Void) -> AnyView)?
  @State private var selected: PreferencesCategory
  @State private var hovered: PreferencesCategory?
  /// The sheet over Settings (`SettingsSheet`), if one is up.
  @State private var sheet: SettingsSheet?
  /// Settings' search (2026-11-26): what's typed in the title row's field, and the held result.
  @State private var query = ""
  @State private var held = 0
  @FocusState private var searchFocused: Bool
  /// Opened plain (the Dew Settings command, ⌘,), with no tab named: the field takes the focus.
  private let openedPlain: Bool

  public init(env: CommandEnvironment, selected: PreferencesCategory?, sites: SitePreferencesHost? = nil, passwords: (() -> AnyView)? = nil,
              profiles: (() -> AnyView)? = nil, surface: AnyView? = nil, lookThumbnail: ((ColorSchemeSetting, CGFloat) -> AnyView)? = nil,
              appIcons: AppIconChoices? = nil, dialog: ((SensitiveOperation, _ close: @escaping @MainActor () -> Void) -> AnyView)? = nil,
              signIn: ((_ close: @escaping @MainActor () -> Void) -> AnyView)? = nil) {
    self.env = env
    self.dialog = dialog
    self.signIn = signIn
    self.surface = surface
    self.lookThumbnail = lookThumbnail
    self.appIcons = appIcons
    self.sites = sites
    self.passwords = passwords
    self.profiles = profiles
    openedPlain = selected == nil
    // A tab this build leaves out (no AI, no password manager, no profiles, no tweaks yet) opens General instead.
    let wanted = selected ?? .general
    let missing = (wanted == .passwordManager && passwords == nil) || (wanted == .profiles && profiles == nil)
      || (wanted == .tweaks && env.context.tweakLibrary?.tweaks.isEmpty != false)
      || wanted == .dewAgent
    // A sub-page opens as a sheet over its tab (2026-11-17): Site Search over General, and so on.
    let shown = missing ? .general : wanted
    _selected = State(initialValue: Self.sheetHost(shown) ?? shown)
    _sheet = State(initialValue: Self.subPageSheet(shown, env: env))
  }

  /// The tab a sub-page's sheet opens over; nil, `category` is a tab of its own.
  public static func sheetHost(_ category: PreferencesCategory) -> PreferencesCategory? {
    switch category {
    case .siteSearch: return .general
    case .websiteSettings(.manageWebsiteData): return .websiteSettings(.settings)
    case .agentAccess: return .advanced
    default: return nil
    }
  }

  /// A sub-page as a sheet over its tab (they were pages of their own, with a "‹ General" link back). Nil for a tab.
  static func subPageSheet(_ category: PreferencesCategory, env: CommandEnvironment) -> SettingsSheet? {
    switch category {
    case .siteSearch:
      return .panel(id: "siteSearch", title: "Site Search", subtitle: "Type a keyword in Lazy Search, then press Tab, to search its site.",
                    category: category) { SiteSearchPreferencesView(env: env, back: nil) }
    case .websiteSettings(.manageWebsiteData):
      return .panel(id: "websiteData", title: "Website data", subtitle: WebsiteDataManagerView.intro, category: category) {
        WebsiteDataManagerView(env: env)
      }
    case .agentAccess:
      return .panel(id: "agentAccess", title: "Agent access", subtitle: AgentAccessView.intro, category: category) {
        AgentAccessView(store: AgentGrantStore.current, back: nil)
      }
    default:
      return nil
    }
  }

  /// A row's link: a sub-page opens as a sheet over this tab; another tab is shown.
  private func go(_ category: PreferencesCategory) {
    if let sub = Self.subPageSheet(category, env: env) { present(sub) } else { selected = category }
  }

  /// Settings with `sheet` shown over it: what's under it dimmed, out of reach and hidden from VoiceOver.
  init(_ view: PreferencesModalView, sheet: SettingsSheet?) {
    self = view
    _sheet = State(initialValue: sheet)
  }

  public var body: some View {
    settings
      .disabled(sheet != nil)
      .accessibilityHidden(sheet != nil)
      .overlay { sheetLayer }
      .environment(\.settingsSheets, SettingsSheetPresenter(present: present, close: closeSheet))
      .onAppear(perform: armSheet)
      .onAppear(perform: focusOnOpen)
      .onChange(of: sheet?.id) { _, _ in armSheet() }
      .onChange(of: query.isEmpty) { _, _ in armSheet() }
      .onChange(of: query) { _, now in
        held = 0
        // New text ends a jump's mark; the text a jump itself clears doesn't (this runs after the jump has drawn it).
        if !now.isEmpty { SettingsJump.clear() }
      }
  }

  /// Esc and a click on the window's backdrop reach the sheet before Settings (`ModalCenter.clickOut`); every
  /// `ModalCenter.present` clears the hook, so a Settings that goes away needs no clean-up of its own (an
  /// old view's onDisappear could clear a new Settings' hook). `dew ui state`
  /// names the sub-page a sheet shows. Also on appear: a sheet Settings opens with (a sub-page) gets them too.
  private func armSheet() {
    if sheet == nil {
      // Esc with text in the search clears it (and shows the tab again); with none, Settings closes as before.
      let searching = !query.isEmpty
      env.modals.childClickOut = !searching ? nil : { [endSearch] keyboardShortcut in
        guard keyboardShortcut else { return false }
        endSearch()
        return true
      }
    } else {
      env.modals.childClickOut = { [closeSheet, sheet] keyboardShortcut in
        guard let sheet else { return false }
        Self.sheetClickOut(sheet, keyboardShortcut: keyboardShortcut, close: closeSheet)
        return true
      }
    }
    env.modals.shownPreferencesCategory = sheet?.category ?? selected
    env.modals.shownSettingsSheetID = sheet?.id
  }

  /// Esc or a click outside a sheet: a panel closes; a confirmation runs its Cancel button on Esc and ignores clicks, as
  /// the alert it replaces did (`ModalCenter.clickOut`'s `.sensitiveOperation`).
  static func sheetClickOut(_ sheet: SettingsSheet, keyboardShortcut: Bool, close: () -> Void) {
    switch sheet.kind {
    case .panel, .signIn:
      close()
    case .dialog(let operation):
      guard keyboardShortcut else { return }
      operation.buttons.last { $0.style == .cancelAction && $0.shortcutEnabled }?.action()
      close()
    }
  }

  private func present(_ new: SettingsSheet) {
    if case .signIn = new.kind, signIn == nil {
      // No card to draw it with (tests): Sign in replaces Settings, as before.
      env.modals.present(.signIn)
      return
    }
    if case .dialog(let operation) = new.kind, dialog == nil {
      // No alert look to draw it with (tests): it replaces Settings, as before, and each button (Esc's Cancel too)
      // dismisses it, as a sheet's close did.
      var alert = operation
      let modals = env.modals
      alert.buttons = operation.presentedButtons { modals.dismiss() }
      modals.present(.sensitiveOperation(alert))
      return
    }
    sheet = new
  }

  private func closeSheetIfShowing(_ token: UUID) {
    if sheet?.token == token { closeSheet() }
  }

  private func closeSheet() {
    let closing = sheet
    sheet = nil
    closing?.onClose?()
  }

  @ViewBuilder private var sheetLayer: some View {
    if let sheet {
      // Centred over Settings.
      ZStack {
        Color.black.opacity(SettingsSheetMetrics.dimOpacity)
          .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.sheetRadius, style: .continuous))
          .contentShape(Rectangle())
          .onTapGesture { Self.sheetClickOut(sheet, keyboardShortcut: false, close: closeSheet) }
          .e2eFrame("preferences.sheet.dim")
        switch sheet.kind {
        case .panel(let title, let content, let footer):
          SettingsPanelSheet(title: title, content: content, footer: footer, subtitle: sheet.subtitle, surface: surface, close: closeSheet)
            .e2eFrame("preferences.sheet.\(sheet.id)")
        case .dialog(let operation):
          dialog?(operation, closeSheet)
            .compositingGroup()
            .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
        case .signIn:
          // Sign-in finishes late (a link, a code check): its close ends this card only, never a sheet shown since.
          signIn?({ [token = sheet.token] in closeSheetIfShowing(token) })
            .compositingGroup()
            .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
            .e2eFrame("preferences.sheet.signIn")
        }
      }
      .id(sheet.id)
    }
  }

  private var settings: some View {
    VStack(spacing: 12) {
      // The title row's centre is the search field (the title field); the tabs say what the window is.
      ZStack {
        HStack(spacing: 10) {
          PrefCloseButton { env.modals.dismissCancelled() }
          Spacer()
        }
        SettingsSearchField(text: $query, focused: $searchFocused, onKey: searchKey)
        // ⌘F, on any tab (Shortcuts' own search stays a click away): Settings' search.
        Button("") { if sheet == nil { searchFocused = true } }
          .keyboardShortcut("f", modifiers: .command)
          .buttonStyle(.plain)
          .opacity(0)
          .frame(width: 0, height: 0)
          .accessibilityHidden(true)
      }
      .layoutPriority(-1)

      // The tabs share the cards' width; tabs without content in this build are left out.
      HStack(alignment: .top, spacing: 4) {
        let found = searchPageShown ? results : []
        ForEach(PreferencesCategory.allCases.filter(isAvailable), id: \.name) { category in
          tabButton(category, results: found)
        }
      }
      .frame(width: 744)
      .layoutPriority(2)

      // While there's text, the results are a page over the tab's, which stays mounted under them so ending the
      // search shows it as it was.
      let searchPage = searchPageShown
      ZStack(alignment: .top) {
        content
          .opacity(searchPage ? 0 : 1)
          .allowsHitTesting(!searchPage)
          .accessibilityHidden(searchPage)
          // Its rows' tags report no frame meanwhile, so nothing points at a row under the results.
          .environment(\.e2eFramesHidden, searchPage)
        if searchPage {
          SettingsSearchPage(env: env, query: query, results: results, held: held) { jump(to: $0) }
        }
      }
        .padding(.horizontal, 20)
        .frame(width: 784, height: SettingsMetrics.pageHeight, alignment: .top)
    }
    // Behind a sheet: blurred so only the sheet is in focus (2026-11-17).
    .blur(radius: sheet == nil ? 0 : SettingsSheetMetrics.blurRadius)
    .animationWrapper(.easeOut(duration: 0.18), value: sheet?.id)
    .fixedSize(horizontal: true, vertical: true)
    .padding(15)
    .background { if let surface { surface } else { theme.background } }
    .panelOverlay(showOverlay: true, cornerRadius: SettingsMetrics.sheetRadius)
    // For `dew ui state`, which can't read this view's state.
    .onAppear { env.modals.shownPreferencesCategory = sheet?.category ?? selected }
    .onChange(of: selected) { _, now in env.modals.shownPreferencesCategory = sheet?.category ?? now }
  }

  // MARK: - Search

  /// The tabs this build has, for the search's list.
  private var searchEntries: [SettingsSearchEntry] {
    SettingsSearch.entries(available: isAvailable).filter { SettingsSearch.shownNow($0, env: env) }
  }
  private var results: [SettingsSearchEntry] {
    let found = SettingsSearch.search(query, in: searchEntries)
    // Grouped by tab, in the tabs' order: the held row is the top one on screen, and ↓ goes down the page.
    let order = PreferencesCategory.allCases
    return found.enumerated().sorted { a, b in
      let ta = order.firstIndex { a.element.tab.isSameTab(as: $0) } ?? 0, tb = order.firstIndex { b.element.tab.isSameTab(as: $0) } ?? 0
      return ta != tb ? ta < tb : a.offset < b.offset
    }.map(\.element)
  }
  /// The results are showing over the tab's page.
  private var searchPageShown: Bool { !query.isEmpty && sheet == nil }

  /// Settings opened plain (the Dew Settings command, ⌘,): the field has the focus, so typing searches at once
  /// (2026-11-26). Opened at a named tab, a sub-page or a scroll target it doesn't; ⌘F focuses it.
  private func focusOnOpen() {
    guard openedPlain, sheet == nil, env.settingsScrollTarget == nil else { return }
    DispatchQueue.main.async { searchFocused = true }
  }

  private func searchKey(_ key: SettingsSearchKey) -> KeyPress.Result {
    let found = results
    guard searchPageShown, !found.isEmpty else { return .ignored }
    switch key {
    case .up: held = max(0, held - 1)
    case .down: held = min(found.count - 1, held + 1)
    case .enter: jump(to: found[min(held, found.count - 1)])
    }
    return .handled
  }

  /// Clears the search, so the tab's page shows again (Esc, a tab clicked, a jump).
  private func endSearch() {
    query = ""
    held = 0
  }

  /// To `entry`'s row: its tab, then (once the page has laid it out) scrolled a third down and marked with the guide's
  /// brackets. A row only shown while another switch is on lands on that switch.
  private func jump(to entry: SettingsSearchEntry) {
    // The row, or the switch that shows it while it's hidden (`SettingsSearch.landing`): its tab is the one to open.
    let chain = SettingsSearch.landing(entry, in: SettingsSearch.entries(available: isAvailable), env: env)
    let tab = chain.first?.tab ?? entry.tab
    // The window the pick was made in (a key press or a click there), so another window's Settings is never marked.
    let window = NSApp.keyWindow
    endSearch()
    searchFocused = false
    if !selected.isSameTab(as: tab) { selected = tab }
    let colour = NSColor(theme.accent)
    let animated = env.context.boolPreference(.enableAnimations)
    guard !entry.isTab, let window else { return }
    // The new tab's page is built on the next turns: look for the row for up to half a second, while the person
    // hasn't moved on (typed again, picked another tab or result).
    let me = SettingsJump.begin()
    func attempt(_ left: Int) {
      guard SettingsJump.isLatest(me), query.isEmpty, selected.isSameTab(as: tab) else { return }
      if let found = SettingsJump.target(chain, in: window) {
        SettingsJump.reveal(found.view, colour: colour, animated: animated)
      } else if left > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { attempt(left - 1) }
      }
    }
    DispatchQueue.main.async { attempt(16) }
  }

  private func tabButton(_ category: PreferencesCategory, results: [SettingsSearchEntry]) -> some View {
    // While the results show, no tab is lit and tabs with no match fade.
    let searching = searchPageShown
    let isSelected = !searching && selected.isSameTab(as: category)
    let matches = !searching || results.contains { $0.tab.isSameTab(as: category) }
    let color = isSelected ? theme.accent : Color.primary.opacity(0.75)
    return Button { endSearch(); searchFocused = false; selected = category } label: {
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
      .opacity(matches ? 1 : 0.45)
    }
    .buttonStyle(.dewPlain)
    .background(theme.accent.opacity(isSelected ? 0.1 : (hovered == category ? 0.05 : 0)))
    .smoothCornerRadius(8)
    .cmdHover { hovered = $0 ? category : nil }
    .accessibilityIdentifier("preferences.category.\(category.name)")
    .uiAnchor("preferences.category.\(category.name)")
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
    case .general: GeneralPreferencesView(env: env, lookThumbnail: lookThumbnail, appIcons: appIcons) { go($0) }
    case .siteSearch: SiteSearchPreferencesView(env: env) { selected = .general }
    // A build without AI has no AI tab: Advanced.
    case .dewAgent: AdvancedPreferencesView(env: env)
    case .pagesAndLinks: PagesAndLinksPreferencesView(env: env, sites: sites) { go($0) }
    case .websiteSettings(let section): WebsitePreferencesView(env: env, section: section, sites: sites) { go($0) }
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
  @Environment(\.settingsSheets) private var sheets

  private var defaultsProvider: (any ExtensionDefaultsProviding)? { env.extensions as? any ExtensionDefaultsProviding }

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
      let provider = defaultsProvider
      if provider != nil {
        SettingsGroup {
          if let provider {
            // Didn't install (offline, the store or Chrome said no): the pick stays, and the row says so, with Try again.
            let current = provider.currentPasswordManager
            let filling = provider.passwordManagerChoices.first { $0.id == current }?.title
            SettingsDefaultPicker("Password manager", subtitle: "Fills in and saves your logins, addresses and cards.",
                                  install: provider.defaultInstall(.passwordManager),
                                  meanwhile: current == ExtensionDefaults.off || filling == nil ? "Nothing fills in your logins until it's in."
                                    : "\(filling ?? "") fills in your logins until it's in.",
                                  id: "passwords.manager",
                                  selection: Binding(get: { _ = revision; return provider.currentPasswordManager },
                                                     set: { provider.setDefaultPasswordManager($0); revision += 1 }),
                                  choices: provider.passwordManagerChoices.filter { $0.id != ExtensionDefaults.off }.map { DewChoice($0.title, $0.id) }) {
              provider.retryDefaultInstall(.passwordManager)
              revision += 1
            }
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
        return [Choice(id: ExtensionDefaults.builtIn, icon: .symbol("shield.checkerboard"), title: "uBlock Origin Lite", selected: true) {}]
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
  /// The new waypoint being typed, kept while the sheet closes and opens again.
  @State private var ruleDraft = LinkRuleDraft()
  @Environment(\.settingsSheets) private var sheets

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
        LinkPreviewModePicker(env: env, id: "Preview links in the mini-window first")
          .settingsUnavailable(!routes)
          .uiAnchor("settings.link-preview")
        // Variant B (2026-11-16): the button opens the rules in a sheet over Settings.
        // The row isn't greyed while Dew doesn't get the links, so its rules can still be seen, greyed.
        LinkRulesRow(env: env, buttonTitle: "Set waypoints…") {
          sheets?.present(Self.waypointsSheet(env: env, editor: editor, draft: $ruleDraft, routes: routes) {
            sheets?.close()
            navigate(.general)
          })
        }
        AppsOpenedWithoutAskingRows(env: env)
          .settingsRowPadding()
          .settingsSearchAnchor(title: "Apps that open without asking")
      }
      SettingsGroup("Hover and peek") {
        SettingsToggle("Show a link's address on hover", subtitle: "The address shows at the bottom of the page.", id: "Preview URL",
                       isOn: pref(.showLinksOnHover))
          .uiAnchor("settings.preview-links")
        SettingsToggle("Peek links from pinned pages", subtitle: "Links to other sites show over the pinned page. ⌘-click opens them as a page.",
                       isOn: pref(.peekAppletLinks))
          .uiAnchor("settings.peek-applet-links")
        SettingsToggle("Peek links from locked pages", subtitle: "Links to other sites show over the locked page. ⌘-click opens them as a page.",
                       isOn: pref(.peekLockedPageLinks))
          .uiAnchor("settings.peek-locked-page-links")
      }
      SettingsGroup("Pages from this Mac") {
        SettingsToggle("Show the project behind local pages",
                       subtitle: "On localhost pages, Dew reads which folder serves them. Nothing leaves your Mac.",
                       isOn: pref(.localProjects))
          .uiAnchor("settings.local-projects")
        SettingsToggle("Keep dev servers running when Dew quits",
                       subtitle: "Servers Dew starts stop when Dew quits, unless this is on.",
                       isOn: pref(.localProjectsKeepServers))
          .uiAnchor("settings.local-projects-keep-servers")
      }
      // Only with Classic sidebar on: off, the Locked section keeps locked pages on top (`LockedSection`).
      if ctx.boolPreference(.classicSidebar) {
        SettingsGroup("Pages") {
          SettingsToggle("Keep locked pages on top", subtitle: "Locked pages stay at the top of their workspace.", id: "Auto-order locked pages",
                         isOn: Binding(get: { _ = revision; return ctx.boolPreference(.orderedLockedTabList) }, set: { on in
                           if on {
                             // Over Settings, which stays open on this tab (it closed for good when the alert replaced it).
                             let alert = AlertCatalogue.lockedAtTheTop(context: ctx)
                             if let sheets {
                               sheets.present(SettingsSheet(id: "lockedAtTheTop", kind: .dialog(alert), onClose: { revision += 1 }))
                             } else {
                               env.modals.present(.sensitiveOperation(alert))
                             }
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

  /// Waypoints' sheet: the rules (they scroll past the sheet's height), then where links that match no rule go, pinned
  /// under them (never split a feature). `draft` is the new rule being typed, kept when the sheet closes. `routes`
  /// false (links from other apps don't reach Dew): the rules show greyed, and a line at the top says why, its click
  /// (`setDefault`) closing the sheet for General.
  static func waypointsSheet(env: CommandEnvironment, editor: SitePreferenceEditor?, draft: Binding<LinkRuleDraft>? = nil,
                             routes: Bool = true, setDefault: (() -> Void)? = nil) -> SettingsSheet {
    .panel(id: "waypoints", title: LinkRulesCopy.title, subtitle: LinkRulesCopy.subtitle) {
      VStack(spacing: 12) {
        if !routes {
          SettingsLinkRow("Dew isn't your default browser", subtitle: "Waypoints apply once it is. Set it in General.",
                          id: "waypoints.setDefault") { setDefault?() }
            .settingsCard()
        }
        WaypointsSheetRules(env: env, draft: draft)
          .settingsUnavailable(!routes)
      }
    } footer: {
      // The mini-window row too, over where the other links go (looked for it here).
      SettingsGroup {
        LinkPreviewModePicker(env: env, id: "waypoints.previewMode")
        LinkRulesFallback(env: env, editor: editor)
      }
      .settingsUnavailable(!routes)
    }
  }


  private func pref(_ key: AppPreference) -> Binding<Bool> {
    Binding(get: { _ = revision; return env.context.boolPreference(key) }, set: { env.context.setBoolPreference(key, $0); revision += 1 })
  }
}

/// Waypoints' sheet, its card: the rules scroll inside it past `maxHeight` (about five), their bottom edge fading only
/// then; the add row stays under them, in sight.
struct WaypointsSheetRules: View {
  let env: CommandEnvironment
  let draft: Binding<LinkRuleDraft>?
  @State private var rulesHeight: CGFloat = 0
  @State private var viewportHeight: CGFloat = 0

  private var rules: some View {
    LinkRulesEditor(env: env, draft: draft, parts: .rules)
      .settingsRowPadding()
  }

  var body: some View {
    // The card runs down to the footer, as the list sheets' cards do: the rules at its top (scrolling when they don't
    // fit, their bottom edge fading only then), the add row pinned at its bottom.
    let scrolls = rulesHeight > viewportHeight + 1
    VStack(spacing: 0) {
      if env.context.linkRules.isEmpty {
        // The empty state every list sheet shows: centred in its card.
        Text(LinkRulesCopy.empty)
          .font(SettingsMetrics.titleFont)
          .foregroundColor(SettingsMetrics.secondaryText)
          .multilineTextAlignment(.center)
          .padding(.horizontal, 40)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .accessibilityIdentifier("preferences.linkRules.empty")
      } else {
      ScrollView(.vertical, showsIndicators: false) {
        rules.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rulesHeight = $0 }
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(maxHeight: .infinity, alignment: .top)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
      .mask(VStack(spacing: 0) {
        Color.black
        LinearGradient(colors: [.black, scrolls ? .clear : .black], startPoint: .top, endPoint: .bottom).frame(height: 24)
      })
      }
      SettingsHairline()
      LinkRulesEditor(env: env, draft: draft, parts: .addRow)
        .settingsRowPadding()
    }
    .frame(maxHeight: .infinity)
    .settingsCard()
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
