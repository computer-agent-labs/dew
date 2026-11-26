import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of OnboardingSystem (OnboardingSystem.swift): kept apart so the AppKit twin
// compiles the rest without SwiftUI.

extension OnboardingSystem {
  func view(cornerRadius: CGFloat) -> some View { SetupView(system: self, cornerRadius: cornerRadius) }

  /// Magic's tint in the preview: a violet (the new page's gradient leaves the brand accent as it is).
  var magicTint: Color { SetupLookThumbnail.defaultMagicTint }

  // MARK: The preview

  /// The app on the right, as the page shows it: the example profile until an import landed or the user started fresh,
  /// then their own library; what the page sets marked on it.
  var previewSpec: SetupPreviewSpec {
    let usesLibrary = startedFresh || importLanded || importSummary != nil
    let library = app.map { SetupPreviewSpec.library($0.library) } ?? .example
    var spec = usesLibrary ? library : .example
    switch model.page {
    case .importData:
      switch model.importStage {
      case .pick, .profiles:
        break
      case .what, .importing:
        let targets = Set(importRows.filter(isOn).compactMap(\.target))
        spec.highlights = spec.highlights(for: targets)
        spec.badges = true
      case .done:
        // The same rings and badges, turned green.
        let landed = importRows.filter { importSummary?.succeeded.isDisjoint(with: $0.types) == false }
        spec.highlights = spec.highlights(for: Set(landed.compactMap(\.target)))
        spec.badges = true
        spec.checkBadges = true
      }
    case .apps:
      // The applets there before setup, then the picks as they'll land.
      if let app { spec = SetupPreviewSpec.library(app.library, excludingApplets: Set(addedApplets.values)) }
      let picks = pickedApps.compactMap { id in Self.appChoices.first { $0.id == id } }
      spec = spec.withApplets(adding: picks.map { .asset($0.icon) })
      spec.dashedEmpty = true
      // The page quieter, so the applets read first.
      spec.pageVeil = 0.2
      // Zoomed in on the applets, no ring round them (2026-11-18): the frame stays, the sidebar's top fills it.
      spec.focus = SetupPreviewSpec.appletsFocus
    case .browsing:
      // The made-up article with its spam ad, which the ad blocker pops.
      spec = spec.showingArticle(title: PreviewAdPage.pageTitle, icon: .asset("crumb"))
      spec.adBlocked = adBlockerOn
      // New Page's key in the shortcut mode picked.
      spec.newPageKeys = SetupShortcutExample.keys(settings.shortcutMappingMode)
    case .appIcon:
      // The Dock under the window, the icon picked in it.
      spec.overlay = .dock(icon: appIcon.rawValue)
    case .look, .basics, .ai, .agents, .defaultBrowser, .welcome:
      break
    }
    if model.page != .importData, colorScheme == .magic { spec.frameTint = magicTint.opacity(0.15) }
    if model.page != .importData, colorScheme == .custom {
      let theme = customTheme
      spec.customTheme = theme
      // The lit workspace in the theme's accent (none when its main colour is near grey: the example's rose stays).
      if let light = theme.accent(dark: false), let dark = theme.accent(dark: true) {
        spec.accent = Color(rgba: light).opacity(0.45)
        spec.accentDark = Color(rgba: dark).opacity(0.45)
      }
    }
    if model.page == .basics || model.page == .ai {
      // The AI step lights Dew Agent's row (it comes and goes with the switch), Search your way the search's.
      var look = lazySearchLook
      look.aiLit = model.page == .ai
      spec.overlay = .lazySearch(look)
    }
    // macOS's prompt, until Dew is the default (then there's nothing to confirm). While the real one is up, not the
    // picture (two prompts at once, the picture's looking like the one to click): the preview waits for it instead.
    if model.page == .defaultBrowser, !dewIsDefault {
      spec.overlay = askingForDefault ? .macOSAsking : .defaultBrowserAlert(current: defaultBrowserName ?? "Safari")
    }
    // The sidebar as the app will show it: a new account's comes with the workspace row (Classic sidebar off; the
    // Locked section follows the same switch), one already set the way it was keeps its column.
    spec.workspaceRow = app?.preferences.lockedSectionEnabled ?? LockedSection.isEnabled
    return spec
  }

  private var lazySearchLook: SetupPreviewSpec.LazySearch {
    let search = settings.preferredSearchEngine
    return SetupPreviewSpec.LazySearch(search: search.displayTitle, searchIcon: Self.icon(for: search), ai: aiOn)
  }

  // MARK: Icons and names

  /// A search engine's icon: bundled for the usual ones, else its site's.
  static func icon(for engine: SearchEngine) -> SetupPreviewSpec.Icon {
    switch engine {
    case .google: return .asset("google")
    case .perplexity: return .asset("perplexity")
    case .chatGPT: return .asset("chatgpt")
    case .duckDuckGo: return .asset("duckduckgo")
    case .bing: return .asset("bing")
    default: return .site(page: URL(string: engine.searchURLTemplate), favicon: nil)
    }
  }
}
