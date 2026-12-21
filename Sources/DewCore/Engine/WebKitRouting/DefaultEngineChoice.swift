import Foundation

/// Settings › Websites › Default settings › "Engine": where pages open when their site has no Engine of its own.
///
/// Kept in two places, both synced: Preferences' `playProtectedVideoWithWebKit` (the switch it replaces, which builds
/// before this one still read, and kept per Mac) and the default row's `PagePreference.engine` (`webkit` for "Use WebKit
/// for everything"). So an earlier choice reads as the first two cases with nothing moved, and an older build keeps
/// WebKit for protected video on or off as it showed it. Before macOS 15.4 only protected video goes to WebKit
/// (`WebKitRouting.webKitPagesEverywhere`).
public enum DefaultEngineChoice: String, CaseIterable, Sendable {
  /// Every page in Chromium, sites' own Engine choices waiting (the old switch off): nothing switches by itself, but a
  /// protected video that fails still offers Try in WebKit, which loads WebKit then.
  case chromium
  /// Chromium, with the DRM list's streaming sites in WebKit (the default; the old switch on).
  case chromiumWithProtectedVideoInWebKit
  /// "Use WebKit for everything": a page goes to WebKit unless something wins over it (a popup keeps its opener's engine,
  /// the sign-in and payment lock, the Chrome Web Store, the site's own Engine, a saved playback failure).
  case webkit

  public init(protectedVideoInWebKit: Bool, defaultRowEngine: PageEngine?) {
    if defaultRowEngine == .webkit { self = .webkit } else { self = protectedVideoInWebKit ? .chromiumWithProtectedVideoInWebKit : .chromium }
  }

  /// What it stores: Preferences' switch, and the default row's engine.
  public var protectedVideoInWebKit: Bool { self != .chromium }
  public var defaultRowEngine: PageEngine? { self == .webkit ? .webkit : nil }

  /// WebKit routing runs (`WebKitRouting.isOn`).
  public var routes: Bool { self != .chromium }
  /// Where a page goes when nothing else says (`EngineRouter.Input.defaultEngine`).
  public var defaultEngine: PageEngine { self == .webkit ? .webkit : .chromium }

  /// The picker's words.
  public var title: String {
    switch self {
    case .chromium: return "Chromium"
    case .chromiumWithProtectedVideoInWebKit: return "Chromium, WebKit for protected video"
    case .webkit: return "WebKit"
    }
  }

  /// `dew settings`' words (`DewSettings.defaultEngine`).
  public var name: String {
    switch self {
    case .chromium: return "chromium"
    case .chromiumWithProtectedVideoInWebKit: return "chromium-webkit-video"
    case .webkit: return "webkit"
    }
  }
}
