import Foundation
import Observation

/// Where site preferences live (the library's `PagePreference` rows) and what happens after an edit.
@MainActor
public protocol SitePreferenceStore: AnyObject {
  var defaultPreference: PagePreference { get }
  var sitePreferences: [PagePreference] { get }
  func add(_ preference: PagePreference)
  func remove(_ preference: PagePreference)
  /// A preference changed (`nil` = the default row): persist, and apply live to open pages (zoom, user agent,
  /// notification permission, ad blocking).
  func didChange(_ preference: PagePreference?)
  /// The row an edit of `host` changes, `current` being the row the editor shows: `current`, or a new row (added)
  /// when `current` is the default row.
  func row(forEditing current: PagePreference, host: String) -> PagePreference
}

extension SitePreferenceStore {
  public func row(forEditing current: PagePreference, host: String) -> PagePreference {
    guard current.isDefault else { return current }
    let site = PagePreference(host: host)
    add(site)
    return site
  }
}

/// `SitePreferenceStore` over the shared `BrowserLibrary`.
@MainActor
public final class LibrarySitePreferenceStore: SitePreferenceStore {
  public let library: BrowserLibrary
  public var onChange: (PagePreference?) -> Void
  public init(library: BrowserLibrary, onChange: @escaping (PagePreference?) -> Void = { _ in }) {
    self.library = library
    self.onChange = onChange
  }
  public var defaultPreference: PagePreference { library.defaultPagePreference }
  public var sitePreferences: [PagePreference] { library.pagePreferencesArray }
  public func add(_ preference: PagePreference) { library.addPagePreference(preference) }
  public func remove(_ preference: PagePreference) { library.removePagePreference(preference) }
  public func didChange(_ preference: PagePreference?) { onChange(preference) }
}

/// Site settings edited on a private page (nothing of private browsing is kept). The saved rows are read, but an
/// edit goes to the site's row of the session (`BrowserLibrary.privatePagePreferences`, starting from the saved row's
/// values), which is never saved or synced and applies to private pages only. The default row is a copy: editing it
/// changes nothing.
@MainActor
public final class PrivateSitePreferenceStore: SitePreferenceStore {
  public let library: BrowserLibrary
  public var onChange: (PagePreference?) -> Void

  public init(library: BrowserLibrary, onChange: @escaping (PagePreference?) -> Void = { _ in }) {
    self.library = library
    self.onChange = onChange
  }

  public var defaultPreference: PagePreference { library.defaultPagePreference.copy(host: nil) }

  public var sitePreferences: [PagePreference] { library.privatePagePreferences + library.pagePreferencesArray }
  public func add(_ preference: PagePreference) { library.addPrivatePagePreference(preference) }

  /// A row back to the defaults stays while its site has a saved row: it still hides that row from private pages.
  public func remove(_ preference: PagePreference) {
    guard library.pagePreferencesArray.allSatisfy({ PagePreference.normalizedHost($0.host) != PagePreference.normalizedHost(preference.host) })
    else { return }
    library.removePrivatePagePreference(preference)
  }

  public func didChange(_ preference: PagePreference?) { onChange(preference) }

  public func row(forEditing current: PagePreference, host: String) -> PagePreference {
    if let own = library.privatePagePreferences.first(where: { PagePreference.normalizedHost($0.host) == host }) { return own }
    let own = current.isDefault ? PagePreference(host: host) : current.copy(host: host)
    add(own)
    return own
  }
}

public enum SitePermissionKind: String, CaseIterable, Sendable {
  case location = "Location", notifications = "Notifications", camera = "Camera", microphone = "Microphone", autoPlay = "Auto-Play"

  public var icon: String {
    switch self {
    case .location: return "location.fill"
    case .autoPlay: return "play.fill"
    case .camera: return "record.circle.fill"
    case .microphone: return "mic.fill"
    case .notifications: return "bell.badge.fill"
    }
  }

  /// Options offered in the picker.
  public var options: [PagePreference.Permission] { self == .autoPlay ? [.always, .deny, .denyWithSound] : [.always, .ask, .deny] }

  public var contentSetting: ContentSettingKind {
    switch self {
    case .location: return .geolocation
    case .notifications: return .notifications
    case .camera: return .camera
    case .microphone: return .microphone
    case .autoPlay: return .autoplay
    }
  }
}

public extension PagePreference.Permission {
  var text: String {
    switch self {
    case .always: return "Allow"
    case .deny: return "Never"
    case .ask: return "Ask me first"
    case .denyWithSound: return "Silent only"
    }
  }

  /// Chrome content-setting value (Chrome has no "silent only" autoplay: it blocks).
  var contentSettingValue: ContentSettingValue {
    switch self {
    case .always: return .allow
    case .deny, .denyWithSound: return .block
    case .ask: return .ask
    }
  }
}

/// "Load page as" presets (nil = Dew, the engine's own user agent).
public enum SiteUserAgent {
  public static let titles = ["Safari", "Edge", "Chrome", "Mobile"]

  /// The presets' user-agent strings with this build's versions: Safari's from the installed Safari (fallback 17.2),
  /// Chrome / Edge at this Chromium's major version.
  public static func value(for title: String?, chromeMajorVersion: Int = 154, safariVersion: String = installedSafariVersion) -> String? {
    switch title {
    case "Safari":
      return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(safariVersion) Safari/605.1.15"
    case "Edge":
      return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(chromeMajorVersion).0.0.0 Safari/537.36 Edg/\(chromeMajorVersion).0.0.0"
    case "Chrome":
      return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\(chromeMajorVersion).0.0.0 Safari/537.36"
    case "Mobile":
      return "Mozilla/5.0 (iPhone; CPU iPhone OS 16_1_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(safariVersion) Mobile/15E148 Safari/604.1"
    default:
      return nil
    }
  }

  public static let installedSafariVersion: String =
    Bundle(path: "/Applications/Safari.app")?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "17.2"
}

/// Old page-preference rules: effective values fall back to the default row (then the base defaults); editing a host
/// that has no row creates one (all "inherit"); a row equal to the default is deleted; Chrome content settings follow
/// the site row.
public enum SitePreferenceRules {
  @MainActor
  public static func permission(_ kind: SitePermissionKind, of preference: PagePreference) -> PagePreference.Permission? {
    switch kind {
    case .location: return preference.location
    case .notifications: return preference.notifications
    case .camera: return preference.camera
    case .microphone: return preference.microphone
    case .autoPlay: return preference.autoPlay
    }
  }

  @MainActor
  public static func setPermission(_ kind: SitePermissionKind, _ value: PagePreference.Permission?, on preference: PagePreference) {
    switch kind {
    case .location: preference.location = value
    case .notifications: preference.notifications = value
    case .camera: preference.camera = value
    case .microphone: preference.microphone = value
    case .autoPlay: preference.autoPlay = value
    }
  }

  /// Every field inherits or equals the reference (the default row for sites, the base
  /// defaults for the default row). A site row's "Open in mini-window" isn't counted: nothing shows or reads it (a
  /// SigmaOS import or an older build may have left one).
  @MainActor
  public static func matchesDefault(_ preference: PagePreference, defaultPreference: PagePreference) -> Bool {
    let reference = preference.isDefault ? PagePreference.makeBaseDefault() : defaultPreference
    func same<T: Equatable>(_ value: T?, _ ref: T?) -> Bool { value == nil || value == ref }
    return SitePermissionKind.allCases.allSatisfy { same(permission($0, of: preference), permission($0, of: reference)) }
      && same(preference.adBlockSetting, reference.adBlockSetting)
      && same(preference.zoomFactor, reference.zoomFactor)
      && (preference.userAgent == nil || preference.userAgent == reference.userAgent)
      && (!preference.isDefault || same(preference.popOutSetting, reference.popOutSetting))
      && same(preference.openInWorkspace, reference.openInWorkspace)
  }

  /// Content settings Chrome should hold for a site row (inherit → `.default`).
  @MainActor
  public static func contentSettings(for preference: PagePreference) -> [(ContentSettingKind, ContentSettingValue)] {
    var settings = SitePermissionKind.allCases.map { ($0.contentSetting, permission($0, of: preference)?.contentSettingValue ?? .default) }
    let ads: ContentSettingValue
    switch preference.adBlockSetting {
    case .on: ads = .block
    case .off: ads = .allow
    case nil: ads = .default
    }
    settings.append((.ads, ads))
    return settings
  }
}

/// Edits one host's preferences (or the default row) with the same rules (Preferences › Websites, website settings
/// list, page settings popover).
@MainActor
@Observable
public final class SitePreferenceEditor {
  @ObservationIgnored public let store: any SitePreferenceStore
  @ObservationIgnored public let engine: (any BrowserEngine)?
  @ObservationIgnored public let profile: ProfileKind
  /// Normalised host; nil = the default row.
  public let host: String?
  public private(set) var preference: PagePreference
  /// Bumped on every edit (views re-read the reference-type preference).
  public private(set) var revision = 0

  public init(host: String?, store: any SitePreferenceStore, engine: (any BrowserEngine)? = nil, profile: ProfileKind = .shared) {
    let host = PagePreference.normalizedHost(host).flatMap { $0.isEmpty ? nil : $0 }
    self.host = host
    self.store = store
    self.engine = engine
    self.profile = profile
    self.preference = host.flatMap { host in store.sitePreferences.first { PagePreference.normalizedHost($0.host) == host } } ?? store.defaultPreference
  }

  public var title: String { host.map { "Settings for \($0)" } ?? "Default settings" }
  /// Editing a private page's settings (`PrivateSitePreferenceStore`).
  public var isPrivate: Bool { store is PrivateSitePreferenceStore }
  private var defaultPreference: PagePreference { store.defaultPreference }
  public var isDefaultRow: Bool { host == nil }

  // MARK: Effective values

  public func permission(_ kind: SitePermissionKind) -> PagePreference.Permission {
    _ = revision
    return SitePreferenceRules.permission(kind, of: preference) ?? SitePreferenceRules.permission(kind, of: defaultPreference)
      ?? SitePreferenceRules.permission(kind, of: .makeBaseDefault()) ?? .ask
  }

  public var adBlockOn: Bool {
    _ = revision
    return (preference.adBlockSetting ?? defaultPreference.adBlockSetting ?? .on) == .on
  }

  public var popOutOn: Bool {
    _ = revision
    return (preference.popOutSetting ?? defaultPreference.popOutSetting ?? .on) == .on
  }

  /// 50…200 %.
  public var zoomPercent: Int {
    _ = revision
    return Int(((preference.zoomFactor ?? defaultPreference.zoomFactor ?? 1) * 100).rounded())
  }

  /// nil = "Dew".
  public var userAgent: String? {
    _ = revision
    return preference.userAgent ?? defaultPreference.userAgent
  }

  public var openIn: PagePreference.OpenInWorkspace {
    _ = revision
    return preference.openInWorkspace ?? defaultPreference.openInWorkspace ?? .sharedWithMe
  }

  /// "Reset" is enabled when the row differs from what it would inherit.
  public var canReset: Bool {
    _ = revision
    return !SitePreferenceRules.matchesDefault(preference, defaultPreference: defaultPreference)
  }

  // MARK: Edits

  public func setPermission(_ kind: SitePermissionKind, _ value: PagePreference.Permission) {
    mutate { SitePreferenceRules.setPermission(kind, value, on: $0) }
  }

  public func setAdBlock(_ on: Bool) { mutate { $0.adBlockSetting = on ? .on : .off } }
  public func setPopOut(_ on: Bool) { mutate { $0.popOutSetting = on ? .on : .off } }
  public func setZoomPercent(_ percent: Int) { mutate { $0.zoomFactor = Double(percent) / 100 } }
  public func setUserAgent(_ title: String?) { mutate { $0.userAgent = title } }
  public func setOpenIn(_ value: PagePreference.OpenInWorkspace) { mutate { $0.openInWorkspace = value } }

  /// Old "Reset": the default row goes back to the base defaults; a site row takes the default row's values (which
  /// makes it match the default, so it is deleted).
  public func reset() {
    let reference = preference.isDefault ? PagePreference.makeBaseDefault() : defaultPreference
    let target = preference.isDefault ? preference : host.map { store.row(forEditing: preference, host: $0) } ?? preference
    preference = target
    for kind in SitePermissionKind.allCases { SitePreferenceRules.setPermission(kind, SitePreferenceRules.permission(kind, of: reference), on: target) }
    target.adBlockSetting = reference.adBlockSetting
    target.zoomFactor = reference.zoomFactor
    target.userAgent = reference.userAgent
    target.popOutSetting = reference.popOutSetting
    target.openInWorkspace = reference.openInWorkspace
    finishEdit()
  }

  private func mutate(_ change: (PagePreference) -> Void) {
    if let host { preference = store.row(forEditing: preference, host: host) }
    change(preference)
    finishEdit()
  }

  private func finishEdit() {
    var edited: PagePreference? = preference.isDefault ? nil : preference
    if let site = edited, SitePreferenceRules.matchesDefault(site, defaultPreference: defaultPreference) {
      store.remove(site)
      preference = defaultPreference
      edited = site
      applyContentSettings(of: PagePreference(host: host))
    } else if let site = edited {
      applyContentSettings(of: site)
    }
    store.didChange(edited)
    revision += 1
  }

  private func applyContentSettings(of site: PagePreference) {
    guard let engine, let host, let origin = URL(string: "https://\(host)") else { return }
    for (kind, value) in SitePreferenceRules.contentSettings(for: site) {
      engine.setContentSetting(kind, origin: origin, value: value, profile: profile)
    }
  }
}
