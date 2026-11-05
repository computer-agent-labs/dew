import AppKit
import DewCore

/// The Dock's Dew icon: Dew's own (the bundle's `AppIcon.icon`, which follows Light and Dark
/// by itself) or one of the icon set's alternates, picked in Settings › General › Look. Kept per Mac.
///
/// macOS lets a running app change only its Dock tile (`NSApp.applicationIconImage`): Finder, Launchpad and the Dock
/// while Dew is closed keep showing Dew's own. An alternate follows the Mac's Light or Dark mode as Dew's own does: its
/// Dark picture while the Mac is dark (not Dew's theme, which only colours Dew's windows), swapped when that changes.
@MainActor
final class AppIconController {
  static let shared = AppIconController()

  enum Choice: String, CaseIterable {
    case dew, luna, nebula, neptune, mars

    var title: String {
      switch self {
      case .dew: return "Dew"
      case .luna: return "Luna"
      case .nebula: return "Nebula"
      case .neptune: return "Neptune"
      case .mars: return "Mars"
      }
    }

    var detail: String {
      switch self {
      case .dew: return "Default"
      case .luna: return "Paper moon"
      case .nebula: return "Hexflame sun"
      case .neptune: return "Deep Sky sun"
      case .mars: return "Persimmon sun"
      }
    }

    /// Its Dock picture: the icon's 1024 grid (art, margin and shadow) at 512 px, in `App icons` in the asset catalog.
    func image(dark: Bool) -> NSImage? { NSImage(named: "appicon-\(rawValue)-\(dark ? "dark" : "light")") }
  }

  static let defaultsKey = "appIcon"
  /// Scenarios: the Mac's mode, whatever it is.
  static var macIsDarkOverride: Bool?
  static var macIsDark: Bool { macIsDarkOverride ?? (UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark") }

  private(set) var choice: Choice = .dew
  private var defaults: UserDefaults?
  private var appearanceObserver: NSObjectProtocol?

  /// At launch: the Mac's stored pick on the Dock, and from then on follows the Mac's Light or Dark mode.
  func start(defaults: UserDefaults) {
    self.defaults = defaults
    choice = defaults.string(forKey: Self.defaultsKey).flatMap(Choice.init) ?? .dew
    if appearanceObserver == nil {
      appearanceObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
                                                                               object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.apply() }
      }
    }
    apply()
  }

  func select(_ choice: Choice) {
    self.choice = choice
    defaults?.set(choice.rawValue, forKey: Self.defaultsKey)
    apply()
  }

  /// Puts the pick on the Dock: nil gives the Dock the bundle's icon back.
  func apply() {
    NSApp.applicationIconImage = choice == .dew ? nil : choice.image(dark: Self.macIsDark)
  }

  /// Settings' App icon cards.
  var choices: AppIconChoices {
    AppIconChoices(options: Choice.allCases.map { c in
      AppIconChoices.Option(id: c.rawValue, title: c.title, detail: c.detail, light: c.image(dark: false), dark: c.image(dark: true))
    }, selected: { [weak self] in self?.choice.rawValue ?? Choice.dew.rawValue },
       select: { [weak self] id in if let choice = Choice(rawValue: id) { self?.select(choice) } })
  }
}
