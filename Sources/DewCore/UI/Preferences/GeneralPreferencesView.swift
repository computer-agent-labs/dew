import AppKit
import SwiftUI

/// Settings › General (settings redesign, 2026-10-30): what Dew is on this Mac (default browser, downloads,
/// quitting, hints), Lazy Search's engines and blur together, and the look (theme, animations, the top bar). It took
/// Customize's theme and engines and the look rows Advanced held.
struct GeneralPreferencesView: View {
  let env: CommandEnvironment
  /// The app's picture of each look for the theme's cards (`ThemePickerRow.thumbnail`).
  var lookThumbnail: ((ColorSchemeSetting, CGFloat) -> AnyView)?
  /// Look's App icon cards (`AppIconPickerRow`); nil (tests, previews), no row.
  var appIcons: AppIconChoices?
  /// Opens another page of Settings (Search's Site Search).
  var navigate: (PreferencesCategory) -> Void
  @State private var status: DefaultBrowserStatus
  @State private var downloadsFolder: URL?
  @State private var revision = 0

  init(env: CommandEnvironment, lookThumbnail: ((ColorSchemeSetting, CGFloat) -> AnyView)? = nil, appIcons: AppIconChoices? = nil,
       navigate: @escaping (PreferencesCategory) -> Void = { _ in }) {
    self.env = env
    self.lookThumbnail = lookThumbnail
    self.appIcons = appIcons
    self.navigate = navigate
    _status = State(initialValue: env.context.defaultBrowserStatus)
    _downloadsFolder = State(initialValue: env.context.downloadsFolder)
  }

  private func pref(_ key: AppPreference) -> Binding<Bool> {
    Binding(get: { _ = revision; return env.context.boolPreference(key) }, set: { env.context.setBoolPreference(key, $0); revision += 1 })
  }

  var body: some View {
    let ctx = env.context
    let settings = env.settings
    SettingsPage(id: "general") {
      SettingsGroup("Basics") {
        SettingsRow("Default browser", subtitle: status.isDew ? "Dew is your default browser." : "Links from other apps open in another browser.") {
          // Once it is, the subtitle says so and nothing is on the right.
          if !status.isDew {
            SettingsButton("Set as default", id: "setDefault") {
              Task { @MainActor in
                _ = await ctx.makeDefaultBrowser()
                status = ctx.defaultBrowserStatus
              }
            }
          }
        }
        DownloadLocationRow(folder: $downloadsFolder) { ctx.downloadsFolder = $0 }
        SettingsToggle("Ask before quitting", subtitle: "⌘Q asks first, so you don't quit by accident.",
                       isOn: Binding(get: { !settings.settings.blockAccidentalQuitProtection },
                                     set: { settings.settings.blockAccidentalQuitProtection = !$0 }))
          .uiAnchor("settings.quit-protection")
        // The one Tips switch (`enableNudges`, as `dew settings tips`): off, no tour offer, no hints and no shortcut
        // nudges. The row keeps its id from when it was bound to `reduceHints` ("Fewer hints"), which it no longer
        // writes: that setting (slower tooltips, fewer hints) stays whatever it was.
        SettingsToggle("Tips and shortcut hints", subtitle: "Small notes that point out features and their keys.", id: "Fewer hints",
                       isOn: Binding(get: { _ = revision; return ctx.boolPreference(.enableNudges) },
                                     set: { ctx.setBoolPreference(.enableNudges, $0); revision += 1 }))
          .uiAnchor("settings.tips")
        SettingsToggle("Page previews", subtitle: "Rest the pointer on a page in the sidebar to see it.", isOn: pref(.pagePreviews))
          .uiAnchor("settings.page-previews")
        SettingsToggle("Suggestions", subtitle: "Dew suggests a change when you repeat something.", isOn: pref(.suggestions))
          .uiAnchor("settings.suggestions")
        SettingsToggle("Share usage stats", subtitle: "Tells the Dew team which features you use. Never your pages, sites or typing.",
                       isOn: pref(.shareUsageStats))
          .uiAnchor("settings.usage-stats")
        // Published builds with a nightly feed only (`NightlyUpdates`).
        if NightlyUpdates.isAvailable() {
          SettingsToggle("Nightly updates", subtitle: "Get new versions every 3 hours, before everyone else. They may have more bugs.",
                         isOn: Binding(get: { _ = revision; return NightlyUpdates.isOn() },
                                       set: { NightlyUpdates.set($0); revision += 1 }))
        }
      }

      SettingsGroup("Search") {
        SettingsPicker("Search engine", subtitle: "Where Lazy Search sends a search.",
                       selection: Binding(get: { settings.settings.preferredSearchEngine }, set: { settings.settings.preferredSearchEngine = $0 }),
                       choices: SearchEngine.settingsChoices(current: settings.settings.preferredSearchEngine).map { DewChoice($0.displayTitle, $0) })
        .uiAnchor("settings.search-engine")
        SettingsLinkRow("Site Search", subtitle: "Type a keyword, then Tab, to search one site: “yt” for YouTube.",
                        value: Self.siteSearchValue(settings.settings.siteSearchShortcuts.count), id: "general.siteSearch") {
          navigate(.siteSearch)
        }
        SettingsToggle("Blur behind Lazy Search", subtitle: "Softens the page behind it, so you can focus on the search.",
                       isOn: Binding(get: { settings.settings.allowBlurBehindModals }, set: { settings.settings.allowBlurBehindModals = $0 }))
          .uiAnchor("settings.blur-behind-search")
      }

      SettingsGroup("Look") {
        ThemePickerRow(selection: Binding(get: { _ = revision; return ctx.colorScheme }, set: { ctx.colorScheme = $0; revision += 1 }),
                       thumbnail: lookThumbnail, editCustom: { ctx.showThemePicker() }, locked: ctx.themeLockedByIncognito)
        if let appIcons { AppIconPickerRow(choices: appIcons).settingsSearchAnchor(title: "App icon") }
        SettingsToggle("Animations", subtitle: "Turn them off to make Dew feel snappier.", isOn: pref(.enableAnimations))
          .uiAnchor("settings.animations")
        // Every window's, this Mac's only (`SidebarPlacement`).
        SettingsPicker("Sidebar position", subtitle: "Which side of the window the sidebar sits on.",
                       selection: Binding(get: { _ = revision; return ctx.sidebarPlacement }, set: { ctx.sidebarPlacement = $0; revision += 1 }),
                       choices: SidebarPlacement.allCases.map { DewChoice($0.title, $0) })
          .uiAnchor("settings.sidebar-position")
        SettingsToggle("Always show the top bar", subtitle: "When off, move the pointer to the top of the window to bring it back.",
                       isOn: Binding(get: { _ = revision; return !ctx.boolPreference(.enableAutoHideTopbar) },
                                     set: { ctx.setBoolPreference(.enableAutoHideTopbar, !$0); revision += 1 }))
          .uiAnchor("settings.always-show-top-bar")
        SettingsToggle("Website name in the top bar", subtitle: "Hover it to see the full address.", isOn: pref(.showUrlInTitleBar))
          .uiAnchor("settings.url-in-title-bar")
        // "Your buttons": edited in the bars themselves (Settings closes).
        SettingsRow("Buttons", subtitle: "Add your own, hide some, or move them.") {
          SettingsButton("Customize Buttons", id: "editButtons") { env.context.customizeButtons() }
        }
      }
      // The theme alert's Change Theme opens the page here, Theme first.
      .overlay(alignment: .top) {
        SettingsScrollMark(active: env.settingsScrollTarget == "settings.theme") { env.settingsScrollTarget = nil }
      }
    }
    .onAppear { status = ctx.defaultBrowserStatus }
    // Back from macOS's "Use Dew?" after its 6 s wait, or from System Settings › Default web browser: the row says so.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in status = ctx.defaultBrowserStatus }
    // Nightly updates moved by the server's channel while the page is open (`NightlyUpdates.applyServerChannel`).
    .onReceive(NotificationCenter.default.publisher(for: NightlyUpdates.didChange)) { _ in revision += 1 }
  }

  /// Beside Site Search's chevron: how many keywords are the person's own; nothing while there are only the built-in ones.
  static func siteSearchValue(_ own: Int) -> String? {
    own == 0 ? nil : "\(own) of your own"
  }
}

/// The theme as the setup's Look cards, bigger, 5 across (2026-10-30; Custom joined 2026-11-09): a picture of the app in each look, its name
/// and a line on what it does, the chosen one raised with the accent's ring and a check. The pictures are the app's
/// (`thumbnail`, the setup's `SetupLookThumbnail`); without them (tests, previews) a flat swatch of each look.
struct ThemePickerRow: View {
  @Environment(Palette.self) private var palette: Palette?
  @Binding var selection: ColorSchemeSetting
  /// The app's picture of a look, `width` wide.
  var thumbnail: ((ColorSchemeSetting, CGFloat) -> AnyView)?
  /// Opens the theme picker (Custom's card, picked or not); nil: Custom is only picked.
  var editCustom: (() -> Void)?
  /// An incognito workspace is current: the looks can't be picked, and the row says why.
  var locked = false
  @State private var hovered: ColorSchemeSetting?

  /// The setup's order (Magic first), then Custom.
  static let looks: [ColorSchemeSetting] = [.magic, .light, .dark, .system, .custom]
  /// 5 across the card's 716 pt (the 744 pt page less the row's insets), 10 pt apart.
  static let tileWidth: CGFloat = 135
  static let tilePadding: CGFloat = 9
  static var pictureWidth: CGFloat { tileWidth - 2 * tilePadding }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      SettingsRowText(title: "Theme", subtitle: locked ? ThemePickerView.incognitoMessage : "How the window around your pages looks.")
      HStack(spacing: 10) {
        ForEach(Self.looks, id: \.self) { scheme in
          Button {
            selection = scheme
            if scheme == .custom { editCustom?() }
          } label: { tile(scheme) }
            .buttonStyle(.dewPlain)
            .cmdHover { hovered = $0 ? scheme : nil }
            .accessibilityLabel("\(scheme.title) theme")
            .accessibilityAddTraits(selection == scheme ? .isSelected : [])
            .accessibilityIdentifier("preferences.theme.\(scheme.rawValue)")
            .e2eFrame("preferences.theme.\(scheme.rawValue)")
        }
      }
      .disabled(locked)
    }
    .settingsRowPadding()
    .uiAnchor("settings.theme")
  }

  private func tile(_ scheme: ColorSchemeSetting) -> some View {
    let on = selection == scheme
    return VStack(alignment: .leading, spacing: 2) {
      picture(scheme)
      HStack(spacing: 0) {
        Text(scheme.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        Spacer(minLength: 0)
        if on { SettingsChoiceCheck() }
      }
      .frame(height: 18)
      .padding(.top, 5)
      Text(Self.detail(scheme)).font(SettingsMetrics.subtitleFont).foregroundStyle(SettingsMetrics.secondaryText).lineLimit(1)
    }
    .padding(Self.tilePadding)
    .frame(width: Self.tileWidth)
    .settingsChoiceTile(on: on, hovered: hovered == scheme)
  }

  @ViewBuilder private func picture(_ scheme: ColorSchemeSetting) -> some View {
    let width = Self.pictureWidth
    if let thumbnail {
      thumbnail(scheme, width)
    } else {
      let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
      let light = Color(red: 0.95, green: 0.95, blue: 0.94), dark = Color(red: 0.13, green: 0.14, blue: 0.15)
      Group {
        switch scheme {
        case .light: light
        case .dark: dark
        case .system: HStack(spacing: 0) { light; dark }
        case .magic: CommandTheme(palette).accent.opacity(0.35)
        case .custom: CustomThemeSwatch(theme: palette?.customTheme ?? .default)
        }
      }
      .frame(width: width, height: width * 69 / 130)
      .clipShape(shape)
      .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
    }
  }

  /// The setup's lines.
  static func detail(_ scheme: ColorSchemeSetting) -> String {
    switch scheme {
    case .magic: return "Tinted by each site"
    case .light: return "Always light"
    case .dark: return "Always dark"
    case .system: return "Follows your Mac"
    case .custom: return "Your own colours"
    }
  }
}

/// A picked-from card in a row of them (Theme, App icon), as the setup's cards: faint when not picked, raised with the
/// accent's ring when picked.
private struct SettingsChoiceTileBackground: ViewModifier {
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  let on: Bool
  let hovered: Bool

  func body(content: Content) -> some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    content
      .background {
        if on {
          shape.fill(dark ? Color.white.opacity(0.13) : Color.white.opacity(0.85))
            .shadow(color: .black.opacity(dark ? 0.25 : 0.08), radius: 4, y: 1)
            .overlay { shape.strokeBorder(CommandTheme(palette).accent, lineWidth: 1.5) }
        } else {
          shape.fill(dark ? Color.white.opacity(hovered ? 0.1 : 0.06) : Color.white.opacity(hovered ? 0.75 : 0.55))
            .overlay { shape.strokeBorder(dark ? Color.white.opacity(0.1) : Color.black.opacity(0.07), lineWidth: 0.5) }
        }
      }
      .contentShape(shape)
  }
}

extension View {
  func settingsChoiceTile(on: Bool, hovered: Bool) -> some View { modifier(SettingsChoiceTileBackground(on: on, hovered: hovered)) }
}

/// The picked card's mark: the accent's disc with a check in the window's background, the way main actions put their label.
struct SettingsChoiceCheck: View {
  @Environment(Palette.self) private var palette: Palette?

  var body: some View {
    Image(systemName: "checkmark")
      .font(.system(size: 8, weight: .heavy))
      .foregroundStyle(CommandTheme(palette).background)
      .frame(width: 16, height: 16)
      .background(Circle().fill(CommandTheme(palette).accent))
  }
}

/// The Custom theme as a flat picture: its frame's gradient (or colour) with its grain, in the theme's appearance (the
/// window's when it's auto).
public struct CustomThemeSwatch: View {
  let theme: CustomTheme
  @Environment(\.colorScheme) private var colorScheme

  public init(theme: CustomTheme) { self.theme = theme }

  public var body: some View {
    let dark = theme.appearance == .auto ? colorScheme == .dark : theme.appearance == .dark
    let colors = (theme.frameGradient(dark: dark) ?? [theme.frameColor(dark: dark)]).map { Color(rgba: $0) }
    ZStack {
      LinearGradient(colors: colors.count > 1 ? colors : colors + colors, startPoint: .topLeading, endPoint: .bottomTrailing)
      if theme.grain > 0 { ThemeGrain().opacity(theme.grainOpacity) }
    }
  }
}
