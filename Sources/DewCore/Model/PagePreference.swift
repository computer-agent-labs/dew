import Foundation
import Observation

/// Per-host site settings plus one default (host == nil).
/// `nil` means "inherit from default".
@MainActor
@Observable
public final class PagePreference: Identifiable {
  public enum OpenInWorkspace: Hashable, Sendable {
    case workspace(workspaceId: String)
    case sharedWithMe

    public var stringValue: String {
      switch self {
      case .workspace(let id): return id
      case .sharedWithMe: return "sharedWithMe"
      }
    }
    public init?(stringValue: String?) {
      guard let stringValue, !stringValue.isEmpty else { return nil }
      if stringValue == "sharedWithMe" { self = .sharedWithMe } else { self = .workspace(workspaceId: stringValue) }
    }
  }

  public enum Permission: Int, CaseIterable, Sendable {
    case deny = 0, always = 1, ask = 2, denyWithSound = 3
  }
  public enum PopOutSetting: Sendable, Equatable { case on, off }
  public enum AdBlockSetting: Sendable, Equatable { case on, off }

  public let id: UUID
  /// Exact host compared after stripping `www.`; nil for the default preference.
  public var host: String?
  public var camera: Permission? { didSet { if oldValue != camera { touch() } } }
  public var microphone: Permission? { didSet { if oldValue != microphone { touch() } } }
  public var location: Permission? { didSet { if oldValue != location { touch() } } }
  public var notifications: Permission? { didSet { if oldValue != notifications { touch() } } }
  public var autoPlay: Permission? { didSet { if oldValue != autoPlay { touch() } } }
  public var adBlockSetting: AdBlockSetting? { didSet { if oldValue != adBlockSetting { touch() } } }
  public var popOutSetting: PopOutSetting? { didSet { if oldValue != popOutSetting { touch() } } }
  /// Zoom factor (1.0 = 100 %); nil = inherit.
  public var zoomFactor: Double? { didSet { if oldValue != zoomFactor { touch() } } }
  public var userAgent: String? { didSet { if oldValue != userAgent { touch() } } }
  public var openInWorkspace: OpenInWorkspace? { didSet { if oldValue != openInWorkspace { touch() } } }
  /// The engine the person chose for the site (page menu "Open in WebKit" / "Open in Chromium"): it wins over the DRM
  /// list and a saved WebKit failure (`EngineRouter`). nil: Dew decides. Kept on this Mac only (never synced).
  public var engine: PageEngine? { didSet { if oldValue != engine { touch() } } }

  /// The library whose row it is (`BrowserLibrary.pagePreferences` or its default): its changes are saved there. Nil for
  /// a private page's own row, which is never saved.
  @ObservationIgnored weak var library: BrowserLibrary?

  private func touch() { library?.changeLog.touch(self) }

  public init(id: UUID = UUID(), host: String?) {
    self.id = id
    self.host = host
  }

  public var isDefault: Bool { host == nil }

  /// A new row for `host` with this row's values (a private page's own row starts from the saved one).
  public func copy(host: String?) -> PagePreference {
    let p = PagePreference(host: host)
    p.camera = camera; p.microphone = microphone; p.location = location; p.notifications = notifications; p.autoPlay = autoPlay
    p.adBlockSetting = adBlockSetting
    p.popOutSetting = popOutSetting
    p.zoomFactor = zoomFactor
    p.userAgent = userAgent
    p.openInWorkspace = openInWorkspace
    p.engine = engine
    return p
  }

  /// Base defaults (`PagePreference.basePreference`): zoom 100 %, ad block on, autoplay always,
  /// camera/mic/location/notifications ask, pop-outs on, open in Junk drawer.
  public static func makeBaseDefault() -> PagePreference {
    let p = PagePreference(host: nil)
    p.camera = .ask; p.microphone = .ask; p.location = .ask; p.notifications = .ask
    p.autoPlay = .always
    p.adBlockSetting = .on
    p.popOutSetting = .on
    p.zoomFactor = 1
    p.openInWorkspace = .sharedWithMe
    return p
  }

  public nonisolated static func normalizedHost(_ host: String?) -> String? {
    guard let host else { return nil }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }
}
