import Foundation

/// The user agent of every WebKit page: the stock WKWebView user agent
/// with `Version/<installed Safari> Safari/<WebKit token>` after it, through WebKit's public
/// `applicationNameForUserAgent`, so it reads as Safari's. The stock user agent alone when the installed Safari's version
/// can't be validated. No Dew token. Set when the page is made, so it holds through redirects and popups; nothing is
/// forced for a sign-in host. Chromium's user agent doesn't change.
public enum SafariShapedUserAgent {
  /// WebKit's frozen token on macOS (Safari and WKWebView have sent `AppleWebKit/605.1.15` since Safari 11).
  public static let frozenWebKitToken = "605.1.15"

  /// `raw` as a Safari version to send: 2 or 3 numbers (`26.1`, `18.6.1`), major 13 or later; else nil.
  public static func validatedSafariVersion(_ raw: String?) -> String? {
    guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
    let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
    guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.count <= 4 && $0.allSatisfy(\.isASCIIDigit) }),
          let major = Int(parts[0]), major >= 13, major < 100 else { return nil }
    return raw
  }

  /// The `AppleWebKit/<token>` of a user agent, if it has a valid one.
  public static func webKitToken(inUserAgent ua: String) -> String? {
    guard let range = ua.range(of: "AppleWebKit/") else { return nil }
    let token = ua[range.upperBound...].prefix { $0.isASCIIDigit || $0 == "." }
    guard !token.isEmpty, token.split(separator: ".").allSatisfy({ !$0.isEmpty }) else { return nil }
    return String(token)
  }

  /// `applicationNameForUserAgent`: nil keeps the stock user agent.
  public static func applicationName(safariVersion: String?, webKitToken: String = frozenWebKitToken) -> String? {
    guard let version = validatedSafariVersion(safariVersion) else { return nil }
    return "Version/\(version) Safari/\(webKitToken)"
  }

  /// The installed Safari's version (its bundle in /Applications, or the system cryptex's).
  public static func installedSafariVersion() -> String? {
    for path in ["/Applications/Safari.app", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"] {
      if let version = Bundle(path: path)?.infoDictionary?["CFBundleShortVersionString"] as? String { return version }
    }
    return nil
  }
}

private extension Character {
  var isASCIIDigit: Bool { isASCII && isNumber }
}
