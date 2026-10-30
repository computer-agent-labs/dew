import CryptoKit
import Foundation
import IOKit

/// Where and as whom the app talks to Dew's server (`https://api.dewbrowser.com`).
///
/// Cloud sessions name the device that saved them ("Continue where you left off?" offers only another device's session).
public struct DewBackendConfig: Sendable, Equatable {
  public var apiBase: URL
  /// This build's version (`CFBundleShortVersionString`): the version gate and a cloud session's `appVersion`.
  public var appVersion: String
  /// A stable id for this Mac and profile (kept in the profile's defaults).
  public var deviceID: String
  /// "<Computer Name> · Dew", shown where a session or cloud session names its device.
  public var deviceName: String
  /// Apple web sign-in (`client_id` is `appleClientID`).
  public var appleAuthorizeURL: URL
  /// Where Apple's web flow posts its answer. The app catches that post before it leaves the Mac; the URL only has to
  /// be one registered for the Services ID (the server's `/apple-sign-in`).
  public var appleRedirectURL: URL
  /// Google OAuth (the client ID is a public identifier).
  public var googleAuthorizeURL: URL
  public var googleTokenURL: URL
  public var googleClientID: String
  /// Only needed if Google requires it for this client (desktop-type clients); never committed — read from
  /// `Config/backend.local` at build time or the environment (`DEW_GOOGLE_CLIENT_SECRET`).
  public var googleClientSecret: String?
  /// The Services ID Apple's web sign-in names (`Server.appleServicesID`); empty: no Sign in with Apple.
  public var appleClientID: String

  /// `appleRedirectURL` defaults to the server's `/apple-sign-in`.
  public init(apiBase: URL, appVersion: String = Self.bundleVersion(), deviceID: String = "unknown", deviceName: String = Self.defaultDeviceName(),
              appleAuthorizeURL: URL = Self.productionAppleAuthorize, appleRedirectURL: URL = Self.productionAppleRedirect,
              googleAuthorizeURL: URL = Self.productionGoogleAuthorize, googleTokenURL: URL = Self.productionGoogleToken,
              googleClientID: String = Self.googleClientID, googleClientSecret: String? = nil, appleClientID: String = "") {
    self.apiBase = apiBase
    self.appVersion = appVersion
    self.deviceID = deviceID
    self.deviceName = deviceName
    self.appleAuthorizeURL = appleAuthorizeURL
    self.appleRedirectURL = appleRedirectURL
    self.googleAuthorizeURL = googleAuthorizeURL
    self.googleTokenURL = googleTokenURL
    self.googleClientID = googleClientID
    self.googleClientSecret = googleClientSecret
    self.appleClientID = appleClientID
  }

  public static let productionAPI = URL(string: "https://api.dewbrowser.com")!
  public static let productionAppleAuthorize = URL(string: "https://appleid.apple.com/auth/authorize")!
  public static let productionAppleRedirect = URL(string: "https://api.backend.example/apple-sign-in")!
  public static let productionGoogleAuthorize = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
  public static let productionGoogleToken = URL(string: "https://oauth2.googleapis.com/token")!
  public static let googleClientID = "000000000000-backendexample.apps.googleusercontent.com"
  /// Reverse client ID scheme (Google's rule for installed-app clients).
  public static var googleRedirectScheme: String { "com.googleusercontent.apps.000000000000-backendexample" }
  public static var googleRedirectURI: String { googleRedirectScheme + ":/oauthredirect" }

  /// The server a build is made for, as its configuration names it: `DEW_SERVER_URL` and the Apple values in
  /// Config/Backend.xcconfig, which the Info.plist carries (`DewServerURL`, …). The public repository leaves them empty.
  public struct Server: Sendable, Equatable {
    public var api: URL
    /// Apple's Services ID for web sign-in on this server's team; empty: no Sign in with Apple.
    public var appleServicesID: String
    /// Registered on the Services ID: Apple refuses an address it doesn't know. Nil: the server's `/apple-sign-in`.
    public var appleRedirectURL: URL?
    /// Nil: the server's `/auth/apple/return`.
    public var appleBrowserReturnURL: URL?

    public init(api: URL, appleServicesID: String = "", appleRedirectURL: URL? = nil, appleBrowserReturnURL: URL? = nil) {
      self.api = api
      self.appleServicesID = appleServicesID
      self.appleRedirectURL = appleRedirectURL
      self.appleBrowserReturnURL = appleBrowserReturnURL
    }

    /// The server `bundle`'s configuration names, or nil when it names none.
    public static func bundled(_ bundle: Bundle = .main) -> Server? {
      func value(_ key: String) -> String? {
        (bundle.object(forInfoDictionaryKey: key) as? String)
          .map { $0.trimmingCharacters(in: .whitespaces) }
          .flatMap { $0.isEmpty || $0.hasPrefix("$(") ? nil : $0 }
      }
      guard let api = value("DewServerURL").flatMap(URL.init(string:)), api.scheme != nil else { return nil }
      return Server(api: api, appleServicesID: value("DewAppleServicesID") ?? "",
                    appleRedirectURL: value("DewAppleRedirectURL").flatMap(URL.init(string:)),
                    appleBrowserReturnURL: value("DewAppleBrowserReturnURL").flatMap(URL.init(string:)))
    }

    /// This app's server (`bundled()` of the main bundle), read once.
    public static let current: Server? = bundled()
  }

  /// `server`'s config for this device.
  public init(server: Server, deviceID: String, deviceName: String = Self.defaultDeviceName(), appVersion: String = Self.bundleVersion()) {
    self.init(apiBase: server.api, appVersion: appVersion, deviceID: deviceID, deviceName: deviceName,
              appleRedirectURL: server.appleRedirectURL ?? Self.join(server.api, "/apple-sign-in"),
              appleClientID: server.appleServicesID)
  }

  /// This build's own server's config (`Server.current`), or nil in a build made without one.
  public static func bundled(deviceID: String, googleClientSecret: String? = nil) -> DewBackendConfig? {
    Server.current.map {
      var config = DewBackendConfig(server: $0, deviceID: deviceID)
      config.googleClientSecret = googleClientSecret
      return config
    }
  }

  /// Another Dew server (`--dew-api=<url>`): a dev deployment, or the E2E mock (whose Apple and Google stand-ins live
  /// under its API, `__apple/…`, `__google/…`).
  public static func custom(api: URL, deviceID: String, deviceName: String = Self.defaultDeviceName(), googleClientSecret: String? = nil) -> DewBackendConfig {
    let mock = api.path.hasSuffix("/mock-api")
    return DewBackendConfig(apiBase: api, deviceID: deviceID, deviceName: deviceName,
                              appleAuthorizeURL: mock ? api.appendingPathComponent("__apple/auth/authorize") : productionAppleAuthorize,
                              appleRedirectURL: mock ? api.appendingPathComponent("apple-sign-in") : productionAppleRedirect,
                              googleAuthorizeURL: mock ? api.appendingPathComponent("__google/auth") : productionGoogleAuthorize,
                              googleTokenURL: mock ? api.appendingPathComponent("__google/token") : productionGoogleToken,
                              googleClientSecret: googleClientSecret)
  }

  /// The E2E mock (`scripts/mock-dew`, mounted under `/mock-api`).
  public static func mock(api: URL, deviceName: String = "E2E Mac · Dew") -> DewBackendConfig {
    custom(api: api, deviceID: "e2e-device", deviceName: deviceName)
  }

  /// This build's own server (`Server.current`), not another one given at launch.
  public var isProduction: Bool { apiBase == Server.current?.api }

  /// Apple's authorize URL for this sign-in; `nonceHash` is the SHA-256 (hex) of the nonce the server is then given.
  public func appleAuthorizeRequestURL(nonceHash: String) -> URL {
    var components = URLComponents(url: appleAuthorizeURL, resolvingAgainstBaseURL: false)!
    components.queryItems = [
      URLQueryItem(name: "response_type", value: "code id_token"),
      URLQueryItem(name: "response_mode", value: "form_post"),
      URLQueryItem(name: "client_id", value: appleClientID),
      URLQueryItem(name: "redirect_uri", value: appleRedirectURL.absoluteString),
      URLQueryItem(name: "scope", value: "name email"),
      URLQueryItem(name: "nonce", value: nonceHash),
    ]
    return components.url!
  }

  public func api(_ path: String) -> URL { Self.join(apiBase, path) }

  static func join(_ base: URL, _ path: String) -> URL {
    let b = base.absoluteString.hasSuffix("/") ? String(base.absoluteString.dropLast()) : base.absoluteString
    return URL(string: b + (path.hasPrefix("/") ? path : "/" + path))!
  }

  /// The device id for a profile's random id on a given Mac (32 hex characters; the same inputs give the same id).
  public static func deviceID(profileID: String, machineID: String?) -> String {
    let digest = SHA256.hash(data: Data("\(machineID ?? "unknown-mac"):\(profileID)".utf8))
    return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
  }

  /// This Mac's hardware UUID (`IOPlatformUUID`), or nil when IOKit doesn't say.
  public static func machineID() -> String? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    return IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
  }

  public static func bundleVersion(bundle: Bundle = .main) -> String {
    (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "0.0.0"
  }

  /// "<Computer Name> · <app name>".
  public static func defaultDeviceName(bundle: Bundle = .main) -> String {
    let computer = Host.current().localizedName ?? "Mac"
    let app = (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Dew"
    return "\(computer) · \(app)"
  }
}
