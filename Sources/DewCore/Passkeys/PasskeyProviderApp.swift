import Foundation
import Synchronization

/// Whether a Mac app can keep passkeys for macOS's passkey sheet: it carries a credential provider extension
/// (`com.apple.authentication-services-credential-provider-ui`) that says it provides passkeys
/// (`ASCredentialProviderExtensionCapabilities.ProvidesPasskeys`). Read from the app's bundle on disk: whether the
/// person turned the app on in System Settings › General › AutoFill & Passwords isn't something a browser can read.
public enum PasskeyProviderApp {
  static let extensionPoint = "com.apple.authentication-services-credential-provider-ui"

  /// The app at `app` carries a credential provider extension that provides passkeys, in its own bundle or an app it
  /// carries (`scan`).
  public static func providesPasskeys(at app: URL) -> Bool {
    // Asked each time the card draws: the answer is kept until the app's bundle changes (an update).
    let stamp = (try? app.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    if let known = cache.withLock({ $0[app.path] }), known.stamp == stamp { return known.provides }
    let provides = scan(app, depth: 0)
    cache.withLock { $0[app.path] = Answer(stamp: stamp, provides: provides) }
    return provides
  }

  private struct Answer: Sendable { var stamp: Date?; var provides: Bool }
  private static let cache = Mutex<[String: Answer]>([:])

  /// An app's `.appex` files under `Contents/PlugIns`, and the same in the apps nested in its `Contents` (two levels:
  /// `Contents/Library/LoginItems/X.app`, `Contents/Helpers/X.app`), since some managers keep the extension in a login
  /// item or helper app. Frameworks and resources are never walked.
  private static func scan(_ app: URL, depth: Int) -> Bool {
    let fm = FileManager.default
    let contents = app.appendingPathComponent("Contents")
    let plugIns = contents.appendingPathComponent("PlugIns")
    for appex in (try? fm.contentsOfDirectory(at: plugIns, includingPropertiesForKeys: nil)) ?? []
      where appex.pathExtension == "appex" && providesPasskeys(appex: appex) { return true }
    guard depth < 2 else { return false }
    for folder in ["Library/LoginItems", "Helpers", "Applications", "Library"] {
      let dir = contents.appendingPathComponent(folder)
      for nested in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        where nested.pathExtension == "app" && scan(nested, depth: depth + 1) { return true }
    }
    return false
  }

  private static func providesPasskeys(appex: URL) -> Bool {
    let info = appex.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: info),
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let ext = plist["NSExtension"] as? [String: Any],
          ext["NSExtensionPointIdentifier"] as? String == extensionPoint else { return false }
    let capabilities = (ext["NSExtensionAttributes"] as? [String: Any])?["ASCredentialProviderExtensionCapabilities"] as? [String: Any]
    return capabilities?["ProvidesPasskeys"] as? Bool == true
  }
}
