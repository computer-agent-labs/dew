import AppKit
import SwiftUI

/// Settings › General (settings redesign, 2026-10-30): what Dew is on this Mac (default browser, downloads,
/// quitting, hints), Lazy Search's engines and blur together, and the look (theme, animations, the top bar). It took
/// Customize's theme and engines and the look rows Advanced held.
struct GeneralPreferencesView: View {
  let env: CommandEnvironment
  @State private var status: DefaultBrowserStatus
  @State private var downloadsFolder: URL?
  @State private var revision = 0

  init(env: CommandEnvironment) {
    self.env = env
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
        SettingsToggle("Tips and shortcut hints", subtitle: "Small notes that point out features and their keys.", id: "Fewer hints",
                       isOn: Binding(get: { _ = revision; return !ctx.boolPreference(.reduceHints) },
                                     set: { ctx.setBoolPreference(.reduceHints, !$0); revision += 1 }))
      }

      SettingsGroup("Search") {
        SettingsPicker("Search engine", subtitle: "Where Lazy Search sends a search.",
                       selection: Binding(get: { settings.settings.preferredSearchEngine }, set: { settings.settings.preferredSearchEngine = $0 })) {
          ForEach(SearchEngine.allCases.filter(\.usableAsInitialDefault), id: \.self) { Text($0.displayTitle).tag($0) }
        }
        SettingsToggle("Blur behind Lazy Search", subtitle: "Softens the page behind it, so you can focus on the search.",
                       isOn: Binding(get: { settings.settings.allowBlurBehindModals }, set: { settings.settings.allowBlurBehindModals = $0 }))
      }

      SettingsGroup("Look") {
        ThemePickerRow(selection: Binding(get: { _ = revision; return ctx.colorScheme }, set: { ctx.colorScheme = $0; revision += 1 }))
        SettingsToggle("Animations", subtitle: "Turn them off to make Dew feel snappier.", isOn: pref(.enableAnimations))
        SettingsToggle("Always show the top bar", subtitle: "When off, move the pointer to the top of the window to bring it back.",
                       isOn: Binding(get: { _ = revision; return !ctx.boolPreference(.enableAutoHideTopbar) },
                                     set: { ctx.setBoolPreference(.enableAutoHideTopbar, !$0); revision += 1 }))
        SettingsToggle("Website name in the top bar", subtitle: "Hover it to see the full address.", isOn: pref(.showUrlInTitleBar))
      }
    }
    .onAppear { status = ctx.defaultBrowserStatus }
  }
}

/// The theme as 4 picture tiles in one row: a swatch of each look and its name, the chosen one outlined in the accent.
struct ThemePickerRow: View {
  @Environment(Palette.self) private var palette: Palette?
  @Binding var selection: ColorSchemeSetting
  @State private var hovered: ColorSchemeSetting?

  var body: some View {
    let accent = CommandTheme(palette).accent
    VStack(alignment: .leading, spacing: 10) {
      SettingsRowText(title: "Theme", subtitle: Self.subtitle(selection))
      HStack(spacing: 10) {
        ForEach(ColorSchemeSetting.allCases, id: \.self) { scheme in
          Button { selection = scheme } label: {
            VStack(spacing: 6) {
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Self.swatch(scheme))
                .frame(height: 52)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                  .strokeBorder(selection == scheme ? accent : Color.primary.opacity(hovered == scheme ? 0.3 : 0.12),
                                lineWidth: selection == scheme ? 2 : 1))
              Text(scheme.title)
                .font(.system(size: 12, weight: selection == scheme ? .semibold : .regular))
                .foregroundColor(selection == scheme ? accent : .secondary)
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .cmdHover { hovered = $0 ? scheme : nil }
          .accessibilityLabel("\(scheme.title) theme")
          .accessibilityIdentifier("preferences.theme.\(scheme.rawValue)")
          .e2eFrame("preferences.theme.\(scheme.rawValue)")
        }
      }
    }
    .settingsRowPadding()
  }

  static func subtitle(_ scheme: ColorSchemeSetting) -> String {
    switch scheme {
    case .light: return "Always light."
    case .dark: return "Always dark."
    case .system: return "Follows your Mac's Light or Dark setting."
    case .magic: return "Takes its colours from the page you're on."
    }
  }

  static func swatch(_ scheme: ColorSchemeSetting) -> LinearGradient {
    let light = Color(red: 0.95, green: 0.95, blue: 0.94), dark = Color(red: 0.13, green: 0.14, blue: 0.15)
    switch scheme {
    case .light: return LinearGradient(colors: [light, Color(red: 0.86, green: 0.86, blue: 0.85)], startPoint: .topLeading, endPoint: .bottomTrailing)
    case .dark: return LinearGradient(colors: [Color(red: 0.2, green: 0.21, blue: 0.22), dark], startPoint: .topLeading, endPoint: .bottomTrailing)
    case .system:
      return LinearGradient(stops: [.init(color: light, location: 0), .init(color: light, location: 0.5), .init(color: dark, location: 0.5),
                                    .init(color: dark, location: 1)], startPoint: .leading, endPoint: .trailing)
    case .magic:
      return LinearGradient(colors: [Color(red: 0.42, green: 0.35, blue: 0.8), Color(red: 0.18, green: 0.71, blue: 0.79), Color(red: 0.94, green: 0.64, blue: 0.37)],
                            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
  }
}
