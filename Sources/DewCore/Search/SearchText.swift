import Darwin
import Foundation

public extension String {
  /// The receiver is tokenised on ` ./:-` (dropping `www`); every search term except
  /// the last must equal a token, the last must prefix some token. Empty terms match everything.
  func matches(searchTerms: [Substring]) -> Bool {
    var terms = split(omittingEmptySubsequences: true) { " ./:-".contains($0) }
    terms.removeAll { $0 == "www" }
    var searchTerms = searchTerms
    guard let lastSearchTerm = searchTerms.popLast() else { return true }
    return searchTerms.allSatisfy { terms.contains($0) } && terms.contains { $0.hasPrefix(lastSearchTerm) }
  }

  /// Drops the prefix and trims whitespace; returns self if absent.
  func strip(prefix: String) -> String {
    guard hasPrefix(prefix) else { return self }
    return String(dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
  }

  /// Adds "s" unless `count` is 1.
  func pluralize(count: Int) -> String { self + (count == 1 ? "" : "s") }

  func capitalizingFirstLetter() -> String { prefix(1).capitalized + dropFirst() }

  /// localhost, IPv4 or IPv6 literal.
  var isIPAddress: Bool {
    if self == "localhost" { return true }
    var sin = sockaddr_in()
    var sin6 = sockaddr_in6()
    let v4 = withCString { inet_pton(AF_INET, $0, &sin.sin_addr) } == 1
    let v6 = withCString { inet_pton(AF_INET6, $0, &sin6.sin6_addr) } == 1
    return v4 || v6
  }
}

/// Pre-tokenised search target: tokenisation happens once per candidate, not once per keystroke.
public struct SearchTokens: Sendable, Hashable {
  public let tokens: [Substring]
  public init(_ text: String) {
    var tokens = text.split(omittingEmptySubsequences: true) { " ./:-".contains($0) }
    tokens.removeAll { $0 == "www" }
    self.tokens = tokens
  }

  /// Same rule as `String.matches(searchTerms:)`.
  public func matches(_ searchTerms: [Substring]) -> Bool {
    guard let last = searchTerms.last else { return true }
    for term in searchTerms.dropLast() where !tokens.contains(term) { return false }
    return tokens.contains { $0.hasPrefix(last) }
  }
}

public extension URL {
  private var secondLevelDomainComponents: [String] {
    guard let host else { return [] }
    let components = host.components(separatedBy: ".")
    // co.uk / ac.uk take three components (no public-suffix list).
    let suffix = (components.suffix(2) == ["co", "uk"] || components.suffix(2) == ["ac", "uk"]) ? 3 : 2
    return Array(components.suffix(suffix))
  }

  var secondLevelDomain: String? {
    let components = secondLevelDomainComponents
    return components.isEmpty ? nil : components.joined(separator: ".")
  }

  /// "example" for www.example.com; the host itself for IP addresses/localhost.
  var websiteName: String? {
    if host?.isIPAddress == true { return host }
    return secondLevelDomainComponents.first
  }

  /// Old `URL.isWebsite(_:)`: parses; with a scheme → website (`localhost:3000`, `foo:bar`); otherwise the host
  /// (text up to the first "/") must end in a known TLD with valid host characters, or be localhost/IPv4/IPv6.
  static func isWebsite(_ text: String) -> Bool {
    guard let url = URL(string: text) else { return false }
    guard url.scheme == nil else { return true }
    guard let host = text.split(separator: "/").first else { return false }
    let hostDomain = host.split(separator: ".")
    if hostDomain.count > 1, let tld = hostDomain.last, TopLevelDomains.all.contains(String(tld)),
       (host.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) ?? "") == host {
      return true
    }
    return host.split(separator: ":").first.map { String($0).isIPAddress } ?? false
  }
}

/// Google's favicon service for a page URL (Google properties use google.com/favicon.ico).
public enum FaviconURL {
  public static func forPage(_ url: URL) -> URL? {
    guard !BrowserTab.isInternal(url) else { return url }
    guard var host = url.host else { return nil }
    if let websiteName = url.websiteName {
      if websiteName == "google" { return URL(string: "https://www.google.com/favicon.ico") }
      if let range = host.range(of: websiteName) { host = String(host[range.lowerBound...]) }
    }
    return URL(string: "https://www.google.com/s2/favicons?sz=64&domain=\(host)")
  }
}

/// Google `gl` country code for the current time zone.
public enum GoogleCountryCode {
  public static func forTimeZone(_ identifier: String) -> String {
    TimeZoneCountryCodes.map[identifier] ?? "us"
  }
  public static var current: String { forTimeZone(TimeZone.current.identifier) }
}
