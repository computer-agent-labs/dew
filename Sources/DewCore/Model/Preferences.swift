import Foundation
import Observation

/// User preferences, stored as native plist values in an injected
/// `UserDefaults` under Dew's keys (`Keys`, "dew.preferences.…"; earlier builds' names move at launch,
/// `moveLegacyKeys`).
///
/// Every `AppPreference` maps to a property here (`bool(_:)` / `setBool(_:_:)` are exhaustive): a preference can't be
/// stored without the app being able to read it.
@MainActor
@Observable
public final class Preferences {
  @ObservationIgnored private let defaults: UserDefaults

  public var colorScheme: ColorSchemeSetting { didSet { defaults.set(colorScheme.rawValue, forKey: Keys.colorScheme) } }
  /// "Allow Animations" (default on).
  public var enableAnimations: Bool { didSet { defaults.set(enableAnimations, forKey: Keys.enableAnimations) } }
  /// Locked tabs are kept ahead of unlocked ones within each sibling group (default off).
  public var orderedLockedTabList: Bool { didSet { defaults.set(orderedLockedTabList, forKey: Keys.orderedLockedTabList) } }
  /// "Only Color Loaded Page Icons" (Advanced): unloaded tabs render faded, desaturated favicons (default on).
  public var onlyColorLoadedTabIcons: Bool { didSet { defaults.set(onlyColorLoadedTabIcons, forKey: Keys.onlyColorLoadedTabIcons) } }
  public var enableAutomaticPageSuspension: Bool { didSet { defaults.set(enableAutomaticPageSuspension, forKey: Keys.enableAutomaticPageSuspension) } }
  /// Title bar shows the URL instead of the page title.
  public var showURLInTitleBar: Bool { didSet { defaults.set(showURLInTitleBar, forKey: Keys.showURLInTitleBar) } }
  /// "Always show top bar" unchecked.
  public var enableAutoHideTopBar: Bool { didSet { defaults.set(enableAutoHideTopBar, forKey: Keys.enableAutoHideTopBar) } }
  /// "Reduce informational hints" (default off): fewer toasts and shortcut hints.
  public var reduceHints: Bool { didSet { defaults.set(reduceHints, forKey: Keys.reduceHints) } }
  /// "Preview URL": hovering a link shows its address (default off).
  public var showLinksOnHover: Bool { didSet { defaults.set(showLinksOnHover, forKey: Keys.showLinksOnHover) } }
  /// "File download location": the folder downloads are saved to, or `nil` for "Ask me first". The default is the
  /// user's Downloads folder; "Ask me first" is stored as an empty path.
  public var downloadsFolder: URL? { didSet { defaults.set(downloadsFolder?.path ?? "", forKey: Keys.downloadsFolder) } }
  /// "Third-party cookies" (Advanced). Off by default.
  public var allowThirdPartyCookies: Bool { didSet { defaults.set(allowThirdPartyCookies, forKey: Keys.allowThirdPartyCookies) } }
  /// Stored inverted: "High refresh rate (120 FPS)" shows `!prefer60FPS` (default: prefer 60 FPS).
  public var prefer60FPS: Bool { didSet { defaults.set(!prefer60FPS, forKey: Keys.highRefreshRate) } }
  /// Tips ("Enable / Disable tips" command).
  public var enableNudges: Bool { didSet { defaults.set(enableNudges, forKey: Keys.enableNudges) } }
  /// "Notifications — From webpages" (default: show all).
  public var notificationSetting: WebNotificationSetting { didSet { defaults.set(notificationSetting.rawValue, forKey: Keys.notificationSetting) } }
  /// "Glass Window Background" (Team section; default off).
  public var glassBackground: Bool { didSet { defaults.set(glassBackground, forKey: Keys.glassBackground) } }
  /// Experimental "Hardware video on YouTube" (`YouTubeVideoCodec`; default on for now, 2026-10-27).
  public var preferHardwareVideoOnYouTube: Bool {
    didSet { defaults.set(preferHardwareVideoOnYouTube, forKey: Keys.preferHardwareVideoOnYouTube) }
  }
  /// Preferences › External links "Peek links from applets" / "… from locked pages" (default on, 2026-10-28): a link
  /// an applet or a locked page opens as a new page shows in Peek over it instead (`TabRuntime.opensInPeek`).
  public var peekAppletLinks: Bool { didSet { defaults.set(peekAppletLinks, forKey: Keys.peekAppletLinks) } }
  public var peekLockedPageLinks: Bool { didSet { defaults.set(peekLockedPageLinks, forKey: Keys.peekLockedPageLinks) } }
  /// Settings › Advanced "Control Dew from the command line": the `dew` tool (and agents run with it) can use the pages,
  /// settings and shortcuts (`DewControlServer`). Off by default; dev and test launches register it on.
  public var allowCommandLineControl: Bool {
    didSet { defaults.set(allowCommandLineControl, forKey: Keys.allowCommandLineControl) }
  }
  /// "Preferred Language — Default language for translation" (default: the system language, English → English (US)).
  public var preferredLanguage: String { didSet { defaults.set(preferredLanguage, forKey: Keys.preferredLanguage) } }
  /// The translator popover's "Don't show for <Language>" switches: page languages (ISO 639 codes) it no longer opens
  /// for by itself (default none).
  public var languagesWithTranslationDisabled: [String] {
    didSet { defaults.set(languagesWithTranslationDisabled, forKey: Keys.languagesWithTranslationDisabled) }
  }
  /// "Always allow opening <App>" (the "Open <App>?" question): the apps pages open without asking, by bundle id.
  public var appsOpenedWithoutAsking: [String] {
    didSet { defaults.set(appsOpenedWithoutAsking, forKey: Keys.appsOpenedWithoutAsking) }
  }

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    Self.moveLegacyKeys(in: defaults)
    colorScheme = defaults.string(forKey: Keys.colorScheme).flatMap(ColorSchemeSetting.init(rawValue:)) ?? .magic
    enableAnimations = defaults.object(forKey: Keys.enableAnimations) as? Bool ?? true
    orderedLockedTabList = defaults.object(forKey: Keys.orderedLockedTabList) as? Bool ?? false
    onlyColorLoadedTabIcons = defaults.object(forKey: Keys.onlyColorLoadedTabIcons) as? Bool ?? true
    enableAutomaticPageSuspension = defaults.object(forKey: Keys.enableAutomaticPageSuspension) as? Bool ?? true
    showURLInTitleBar = defaults.object(forKey: Keys.showURLInTitleBar) as? Bool ?? false
    enableAutoHideTopBar = defaults.object(forKey: Keys.enableAutoHideTopBar) as? Bool ?? false
    reduceHints = defaults.object(forKey: Keys.reduceHints) as? Bool ?? false
    showLinksOnHover = defaults.object(forKey: Keys.showLinksOnHover) as? Bool ?? false
    downloadsFolder = Self.storedDownloadsFolder(defaults)
    allowThirdPartyCookies = defaults.object(forKey: Keys.allowThirdPartyCookies) as? Bool ?? false
    prefer60FPS = !(defaults.object(forKey: Keys.highRefreshRate) as? Bool ?? false)
    enableNudges = defaults.object(forKey: Keys.enableNudges) as? Bool ?? true
    notificationSetting = defaults.string(forKey: Keys.notificationSetting).flatMap(WebNotificationSetting.init(rawValue:)) ?? .all
    glassBackground = defaults.object(forKey: Keys.glassBackground) as? Bool ?? false
    preferHardwareVideoOnYouTube = defaults.object(forKey: Keys.preferHardwareVideoOnYouTube) as? Bool ?? true
    peekAppletLinks = defaults.object(forKey: Keys.peekAppletLinks) as? Bool ?? true
    peekLockedPageLinks = defaults.object(forKey: Keys.peekLockedPageLinks) as? Bool ?? true
    allowCommandLineControl = defaults.object(forKey: Keys.allowCommandLineControl) as? Bool ?? false
    preferredLanguage = defaults.string(forKey: Keys.preferredLanguage) ?? TranslationLanguage.defaultPreferred()
    languagesWithTranslationDisabled = defaults.stringArray(forKey: Keys.languagesWithTranslationDisabled) ?? []
    appsOpenedWithoutAsking = defaults.stringArray(forKey: Keys.appsOpenedWithoutAsking) ?? []
    // Retired: the "Liquid Glass" setting (2026-09-30 → 10-01; the glass is on wherever macOS has it) and the review
    // builds' Liquid Glass slider.
    for key in ["liquidGlass", "liquidGlassTint"] where defaults.object(forKey: key) != nil { defaults.removeObject(forKey: key) }
  }

  /// The user's Downloads folder (the default download location).
  public nonisolated static var defaultDownloadsFolder: URL {
    FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath()
  }

  private static func storedDownloadsFolder(_ defaults: UserDefaults) -> URL? {
    guard let path = defaults.string(forKey: Keys.downloadsFolder) else { return defaultDownloadsFolder }
    return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
  }

  // MARK: Bool preferences by key (commands, Preferences rows)

  public func bool(_ key: AppPreference) -> Bool {
    switch key {
    case .allowThirdPartyCookies: return allowThirdPartyCookies
    case .showLinksOnHover: return showLinksOnHover
    case .enableAutomaticPageSuspension: return enableAutomaticPageSuspension
    case .enableAutoHideTopbar: return enableAutoHideTopBar
    case .enableAnimations: return enableAnimations
    case .reduceHints: return reduceHints
    case .orderedLockedTabList: return orderedLockedTabList
    case .showUrlInTitleBar: return showURLInTitleBar
    case .prefer60FPS: return prefer60FPS
    case .enableNudges: return enableNudges
    case .onlyColorLoadedTabIcons: return onlyColorLoadedTabIcons
    case .glassBackground: return glassBackground
    case .preferHardwareVideoOnYouTube: return preferHardwareVideoOnYouTube
    case .peekAppletLinks: return peekAppletLinks
    case .peekLockedPageLinks: return peekLockedPageLinks
    case .allowCommandLineControl: return allowCommandLineControl
    }
  }

  public func setBool(_ key: AppPreference, _ value: Bool) {
    switch key {
    case .allowThirdPartyCookies: allowThirdPartyCookies = value
    case .showLinksOnHover: showLinksOnHover = value
    case .enableAutomaticPageSuspension: enableAutomaticPageSuspension = value
    case .enableAutoHideTopbar: enableAutoHideTopBar = value
    case .enableAnimations: enableAnimations = value
    case .reduceHints: reduceHints = value
    case .orderedLockedTabList: orderedLockedTabList = value
    case .showUrlInTitleBar: showURLInTitleBar = value
    case .prefer60FPS: prefer60FPS = value
    case .enableNudges: enableNudges = value
    case .onlyColorLoadedTabIcons: onlyColorLoadedTabIcons = value
    case .glassBackground: glassBackground = value
    case .preferHardwareVideoOnYouTube: preferHardwareVideoOnYouTube = value
    case .peekAppletLinks: peekAppletLinks = value
    case .peekLockedPageLinks: peekLockedPageLinks = value
    case .allowCommandLineControl: allowCommandLineControl = value
    }
  }

  /// Where earlier builds kept each preference: their earlier names.
  static let legacyKeys: [(key: String, legacy: String)] = [
      (Keys.colorScheme, "preferredColorScheme"),
      (Keys.enableAnimations, "enableAnimations"),
      (Keys.orderedLockedTabList, "orderedLockedTabList"),
      (Keys.onlyColorLoadedTabIcons, "onlyColorLoadedTabIcons"),
      (Keys.enableAutomaticPageSuspension, "enableAutomaticPageSuspension"),
      (Keys.showURLInTitleBar, "showUrlInTitleBar"),
      (Keys.enableAutoHideTopBar, "enableAutoHideTopbar"),
      (Keys.reduceHints, "reduceHints"),
      (Keys.showLinksOnHover, "showLinksOnHover"),
      (Keys.downloadsFolder, "downloadsFolderURL"),
      (Keys.allowThirdPartyCookies, "allowThirdPartyCookies"),
      (Keys.enableNudges, "enableNudges"),
      (Keys.notificationSetting, "notificationSetting"),
      (Keys.glassBackground, "glassBackground"),
      (Keys.preferHardwareVideoOnYouTube, "preferHardwareVideoOnYouTube"),
      (Keys.peekAppletLinks, "peekAppletLinks"),
      (Keys.peekLockedPageLinks, "peekLockedPageLinks"),
      (Keys.preferredLanguage, "preferredLanguage"),
      (Keys.languagesWithTranslationDisabled, "languagesWithTranslationDisabled"),
      (Keys.appsOpenedWithoutAsking, "appsOpenedWithoutAsking"),
      // Dew Agent's (`DewAgentSettings`, the same defaults; moved here, before the backend reads them).
      (DewAgentSettings.Keys.model, "chatBotModel"),
  ]

  /// Earlier builds' values move to Dew's keys (once: the old keys go). "prefer60FPS" was stored inverted.
  static func moveLegacyKeys(in defaults: UserDefaults) {
    for (key, legacy) in legacyKeys {
      guard let value = defaults.object(forKey: legacy) else { continue }
      if defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
      defaults.removeObject(forKey: legacy)
    }
    if let prefer60 = defaults.object(forKey: "prefer60FPS") as? Bool {
      if defaults.object(forKey: Keys.highRefreshRate) == nil { defaults.set(!prefer60, forKey: Keys.highRefreshRate) }
      defaults.removeObject(forKey: "prefer60FPS")
    }
  }

  public enum Keys {
    public static let colorScheme = "dew.preferences.colorScheme"
    public static let enableAnimations = "dew.preferences.animations"
    public static let orderedLockedTabList = "dew.preferences.lockedPagesFirst"
    public static let onlyColorLoadedTabIcons = "dew.preferences.onlyColorLoadedPageIcons"
    public static let enableAutomaticPageSuspension = "dew.preferences.pageSuspension"
    public static let showURLInTitleBar = "dew.preferences.urlInTitleBar"
    public static let enableAutoHideTopBar = "dew.preferences.autoHideTopBar"
    public static let reduceHints = "dew.preferences.reduceHints"
    public static let showLinksOnHover = "dew.preferences.linkAddressOnHover"
    public static let downloadsFolder = "dew.preferences.downloadsFolder"
    public static let allowThirdPartyCookies = "dew.preferences.thirdPartyCookies"
    /// Not inverted, unlike `prefer60FPS`: true is 120 FPS.
    public static let highRefreshRate = "dew.preferences.highRefreshRate"
    public static let enableNudges = "dew.preferences.tips"
    public static let notificationSetting = "dew.preferences.webNotifications"
    public static let glassBackground = "dew.preferences.glassBackground"
    public static let preferHardwareVideoOnYouTube = "dew.preferences.hardwareVideoOnYouTube"
    public static let peekAppletLinks = "dew.preferences.peekAppletLinks"
    public static let peekLockedPageLinks = "dew.preferences.peekLockedPageLinks"
    public static let allowCommandLineControl = DewWire.commandLineControlKey
    public static let preferredLanguage = "dew.preferences.translationLanguage"
    public static let languagesWithTranslationDisabled = "dew.preferences.languagesNotTranslated"
    public static let appsOpenedWithoutAsking = "dew.preferences.appsOpenedWithoutAsking"
  }
}
