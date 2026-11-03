import AppKit
import Foundation

/// The engine as one account's data sees it. The engine
/// outlives an account switch; the work an account started may not (a sync tick reading its cookies, a cloud-session
/// load or a browser import writing them). Each account's services get one of these, closed when its data closes: from
/// then on what that account's work asks the engine is refused (nothing read, nothing written, no page made), so it
/// never reaches the next account's profiles, whenever it finishes.
@MainActor
public final class AccountScopedEngine: BrowserEngine {
  public let wrapped: any BrowserEngine
  public private(set) var isOpen = true
  /// Engine calls refused since the account closed (diagnostics, tests).
  public private(set) var refusedCalls = 0

  public init(_ engine: any BrowserEngine) {
    wrapped = engine
  }

  /// The account's data closed: nothing of its work reaches the engine any more.
  public func close() {
    isOpen = false
  }

  private func refuse() -> Bool {
    guard !isOpen else { return false }
    refusedCalls += 1
    return true
  }

  /// Hands out a page that's already closed, never made in the engine.
  private static let closedPages = MockBrowserEngine()

  public var delegate: (any BrowserEngineDelegate)? {
    get { wrapped.delegate }
    set { if isOpen { wrapped.delegate = newValue } }
  }
  public var extensions: any ExtensionsController { wrapped.extensions }
  public var canDiscardPages: Bool { wrapped.canDiscardPages }
  public var versionDescription: String { wrapped.versionDescription }

  public func createBrowser(_ config: BrowserConfig) -> any BrowserHandle {
    guard !refuse() else {
      let page = Self.closedPages.createBrowser(config)
      page.close(force: true)
      return page
    }
    return wrapped.createBrowser(config)
  }

  public func setUserScripts(_ scripts: [UserScript]) {
    guard !refuse() else { return }
    wrapped.setUserScripts(scripts)
  }

  public func clearBrowsingData(profile: ProfileKind, since: Date?) async {
    guard !refuse() else { return }
    await wrapped.clearBrowsingData(profile: profile, since: since)
  }

  public func setCookies(_ cookies: [HTTPCookie], profile: ProfileKind) async -> Int {
    guard !refuse() else { return 0 }
    return await wrapped.setCookies(cookies, profile: profile)
  }

  public func importCookies(_ cookies: [CookieRecord], profile: ProfileKind) async -> Int {
    guard !refuse() else { return 0 }
    return await wrapped.importCookies(cookies, profile: profile)
  }

  public func allCookies(profile: ProfileKind) async -> [CookieRecord] {
    guard !refuse() else { return [] }
    return await wrapped.allCookies(profile: profile)
  }

  public func flushCookies(profile: ProfileKind) async {
    guard !refuse() else { return }
    await wrapped.flushCookies(profile: profile)
  }

  public func deleteWebsiteData(sites: [String], profile: ProfileKind) async {
    guard !refuse() else { return }
    await wrapped.deleteWebsiteData(sites: sites, profile: profile)
  }

  public func setContentSetting(_ kind: ContentSettingKind, origin: URL, value: ContentSettingValue, profile: ProfileKind) {
    guard !refuse() else { return }
    wrapped.setContentSetting(kind, origin: origin, value: value, profile: profile)
  }

  public func clearContentSetting(_ kind: ContentSettingKind, origin: URL, ifCurrently value: ContentSettingValue, profile: ProfileKind) {
    guard !refuse() else { return }
    wrapped.clearContentSetting(kind, origin: origin, ifCurrently: value, profile: profile)
  }

  public func reconcileContentSetting(_ kind: ContentSettingKind, origin: URL, value: ContentSettingValue, profile: ProfileKind) {
    guard !refuse() else { return }
    wrapped.reconcileContentSetting(kind, origin: origin, value: value, profile: profile)
  }

  public func contentSetting(_ kind: ContentSettingKind, origin: URL, profile: ProfileKind) -> ContentSettingValue {
    guard !refuse() else { return .default }
    return wrapped.contentSetting(kind, origin: origin, profile: profile)
  }

  public func deleteProfileData(_ profile: ProfileKind) async {
    guard !refuse() else { return }
    await wrapped.deleteProfileData(profile)
  }

  public func setThirdPartyCookiesAllowed(_ allowed: Bool) {
    guard !refuse() else { return }
    wrapped.setThirdPartyCookiesAllowed(allowed)
  }

  public func setColorScheme(_ scheme: BrowserColorScheme) {
    guard !refuse() else { return }
    wrapped.setColorScheme(scheme)
  }

  public func setDefaultContentSetting(_ kind: ContentSettingKind, value: ContentSettingValue) {
    guard !refuse() else { return }
    wrapped.setDefaultContentSetting(kind, value: value)
  }

  public func setPictureInPictureCorners(radius: CGFloat, continuous: Bool) {
    guard !refuse() else { return }
    wrapped.setPictureInPictureCorners(radius: radius, continuous: continuous)
  }

  // The app's own (`AppDelegate`): never refused.
  public func closeAccountProfiles() async { await wrapped.closeAccountProfiles() }
  public func openProfiles(ofAccount account: String) { wrapped.openProfiles(ofAccount: account) }
  public func shutdown() async { await wrapped.shutdown() }
}

public extension BrowserEngine {
  /// The engine itself, under an account's scope (`AccountScopedEngine`).
  var underlying: any BrowserEngine { (self as? AccountScopedEngine)?.wrapped ?? self }
}
