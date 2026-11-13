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
      case .pick:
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
      spec.highlights = [.applets]
      // The page quieter, so the applets' ring reads first.
      spec.pageVeil = 0.2
    case .look, .basics, .defaultBrowser, .welcome:
      break
    }
    if model.page != .importData, colorScheme == .magic { spec.frameTint = magicTint.opacity(0.15) }
    if model.page == .basics {
      spec.overlay = .lazySearch(lazySearchLook)
    }
    // macOS's prompt, until Dew is the default (then there's nothing to confirm). While the real one is up, not the
    // picture (two prompts at once, the picture's looking like the one to click): the preview waits for it instead.
    if model.page == .defaultBrowser, !dewIsDefault {
      spec.overlay = askingForDefault ? .macOSAsking : .defaultBrowserAlert(current: defaultBrowserName ?? "Safari")
    }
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
