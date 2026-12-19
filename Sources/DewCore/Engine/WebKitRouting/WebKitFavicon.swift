import Foundation

/// A WebKit page's own icon, picked as a Chromium page's is (`DewBrowser -onFaviconURLs:`): of the icon links the page
/// has (`<link rel~=icon>`, in document order, as its script reports them), the first that isn't an SVG, else the first;
/// with none, its site's `/favicon.ico`. Only web and `data:` addresses; a page that isn't a web page has none.
public enum WebKitFavicon {
  /// At most this many links are read from a report.
  public static let maxLinks = 20

  public static func pick(_ links: [URL], page: URL?) -> URL? {
    let usable = links.filter { ["http", "https", "data"].contains($0.scheme?.lowercased() ?? "") }
    if let icon = usable.first(where: { $0.pathExtension.lowercased() != "svg" }) ?? usable.first { return icon }
    guard let page, ["http", "https"].contains(page.scheme?.lowercased() ?? ""),
          var site = URLComponents(url: page, resolvingAgainstBaseURL: false), site.host?.isEmpty == false else { return nil }
    site.user = nil
    site.password = nil
    site.path = "/favicon.ico"
    site.query = nil
    site.fragment = nil
    return site.url
  }

  /// The links in a report (a JSON array of addresses); nil when it isn't one.
  public static func links(in json: String) -> [URL]? {
    guard json.utf8.count < 64 * 1024, let list = try? JSONDecoder().decode([String].self, from: Data(json.utf8)) else { return nil }
    return list.prefix(maxLinks).compactMap { URL(string: $0) }
  }
}
