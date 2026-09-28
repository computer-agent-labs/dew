import Foundation

/// Where WebKit keeps a data store's cookies (`binarycookies`, see `BinaryCookiesReader`). Verified on macOS 27 with a
/// synthetic probe app (docs/cookies.md "Store locations").
///
/// `home` is the app's home: the container's `Data` directory for a sandboxed app, the user's home otherwise.
public enum WebKitCookieStores {
  /// `WKWebsiteDataStore.default()`. macOS 27 writes `Library/Cookies/Cookies.binarycookies`; older systems used
  /// `Library/HTTPStorages/<bundle-id>.binarycookies` (listed second, for reading only). Unsandboxed apps: unverified
  /// (CFNetwork's per-app store); prefer identifier stores there.
  public static func defaultStoreFiles(home: URL, bundleID: String) -> [URL] {
    [home.appendingPathComponent("Library/Cookies/Cookies.binarycookies", isDirectory: false),
     home.appendingPathComponent("Library/HTTPStorages/\(bundleID).binarycookies", isDirectory: false)]
  }

  /// `WKWebsiteDataStore(forIdentifier:)` (macOS 14+):
  /// `<home>/Library/WebKit/WebsiteDataStore/<UUID>/Cookies/Cookies.binarycookies` when sandboxed,
  /// `~/Library/WebKit/<bundle-id>/WebsiteDataStore/<UUID>/Cookies/Cookies.binarycookies` when not.
  public static func identifierStoreFile(home: URL, bundleID: String, identifier: UUID, sandboxed: Bool) -> URL {
    var base = home.appendingPathComponent("Library/WebKit", isDirectory: true)
    if !sandboxed { base.appendPathComponent(bundleID, isDirectory: true) }
    return base
      .appendingPathComponent("WebsiteDataStore", isDirectory: true)
      .appendingPathComponent(identifier.uuidString, isDirectory: true)
      .appendingPathComponent("Cookies/Cookies.binarycookies", isDirectory: false)
  }
  // A store kept in a cookie file of its own (SigmaOS's stores) uses that file as is: see
  // `LegacyStoreLocator.defaultCookieFileURL` / `workspaceCookieFileURL`.
}
