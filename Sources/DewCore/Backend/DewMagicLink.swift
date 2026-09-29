import Foundation

/// A Dew sign-in link from the sign-in email: `<api>/auth/link#<token>` (the token stays in the fragment, which never
/// reaches a server). Caught when a page navigates to it, when another app opens it, or when it's pasted or dropped on
/// the sign-in window.
public struct DewMagicLink: Equatable, Sendable {
  public var token: String

  public init(token: String) {
    self.token = token
  }

  /// `apiBase`: the configured server (production, a dev deployment, or the mock mounted under a path).
  public static func parse(_ url: URL, apiBase: URL) -> DewMagicLink? {
    guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
          url.host(percentEncoded: false)?.lowercased() == apiBase.host(percentEncoded: false)?.lowercased(),
          url.port == apiBase.port else { return nil }
    let base = apiBase.path.hasSuffix("/") ? String(apiBase.path.dropLast()) : apiBase.path
    guard url.path == base + "/auth/link", let token = url.fragment(percentEncoded: false), token.count >= 20,
          token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
    return DewMagicLink(token: token)
  }

  /// A link pasted or dropped as text (trims spaces, quotes and angle brackets around it).
  public static func parse(text: String, apiBase: URL) -> DewMagicLink? {
    let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\"'")))
    guard let url = URL(string: trimmed) else { return nil }
    return parse(url, apiBase: apiBase)
  }
}

/// The SigmaOS installed on this Mac: where its sandbox keeps its preferences. Nothing in them is read here.
public enum SigmaOSApp {
  /// Release, then debug bundle.
  public static let bundleIDs = ["com.sigmaos.sigmaos.macos", "com.SigmaOS.SigmaOS"]

  /// Whether SigmaOS has left preferences on this Mac (no read of their contents, so no permission prompt).
  public static func isInstalled(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
    bundleIDs.contains { FileManager.default.fileExists(atPath: home.appendingPathComponent("Library/Containers/\($0)").path) }
  }

  public static func preferencesURL(bundleID: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
    home.appendingPathComponent("Library/Containers/\(bundleID)/Data/Library/Preferences/\(bundleID).plist")
  }
}
