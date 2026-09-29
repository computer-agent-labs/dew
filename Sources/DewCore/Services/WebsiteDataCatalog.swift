import Foundation

/// Preferences › Websites › Data: the sites with stored data in a
/// profile, one row per site (registrable domain), sorted. Chromium has no API listing every site with stored data, so
/// the rows come from the profile's cookies (kind "Cookies"); clearing a site removes its cookies and its site storage.
public enum WebsiteDataCatalog {
  public static func records(from cookies: [CookieRecord]) -> [WebsiteDataRecord] {
    let sites = Set(cookies.compactMap { site(ofCookieDomain: $0.domain) })
    return sites.sorted().map { WebsiteDataRecord(domain: $0, kinds: ["Cookies"]) }
  }

  /// The site a cookie belongs to ("github.com" for ".github.com" or "api.github.com").
  public static func site(ofCookieDomain domain: String) -> String? {
    var host = domain.lowercased()
    while host.hasPrefix(".") { host.removeFirst() }
    guard !host.isEmpty else { return nil }
    return SiteMatching.site(of: host)
  }

  public static func cookie(domain: String, isIn sites: Set<String>) -> Bool {
    site(ofCookieDomain: domain).map(sites.contains) ?? false
  }

  /// Origins whose storage is cleared for a site (http / https, with and without "www.").
  public static func origins(of site: String) -> [String] {
    ["https://\(site)", "https://www.\(site)", "http://\(site)", "http://www.\(site)"]
  }
}
