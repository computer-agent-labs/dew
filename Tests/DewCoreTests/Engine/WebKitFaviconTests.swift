import XCTest
@testable import DewCore

/// A WebKit page's icon, picked as a Chromium page's: its first icon link that isn't an SVG, else its first, else its
/// site's /favicon.ico; never one that isn't a web or data address.
final class WebKitFaviconTests: XCTestCase {
  private let page = URL(string: "https://user:pw@shop.example.com:8443/a/b?q=1#top")!
  private func url(_ s: String) -> URL { URL(string: s)! }

  func testTheFirstIconThatIsntAnSVGElseTheFirstElseTheSites() {
    let rows: [(links: [String], page: URL?, picked: String?, why: String)] = [
      (["https://cdn.example.com/i.svg", "https://cdn.example.com/i-32.png", "https://cdn.example.com/i-64.png"], page,
       "https://cdn.example.com/i-32.png", "the first that isn't an SVG"),
      (["https://cdn.example.com/a.SVG", "https://cdn.example.com/b.svg"], page, "https://cdn.example.com/a.SVG", "all SVG: the first"),
      (["javascript:alert(1)", "ftp://example.com/i.png", "data:image/png;base64,AAAA"], page, "data:image/png;base64,AAAA",
       "only web and data addresses"),
      ([], page, "https://shop.example.com:8443/favicon.ico", "none: the site's, its port kept, nothing else of the page's address"),
      ([], url("file:///Users/x/page.html"), nil, "a file has no site"),
      ([], nil, nil, "no page"),
    ]
    for row in rows {
      XCTAssertEqual(WebKitFavicon.pick(row.links.map(url), page: row.page)?.absoluteString, row.picked, row.why)
    }
  }

  func testAReportIsAJSONListOfAddressesCapped() {
    let many = (0..<30).map { "\"https://e.com/\($0).png\"" }.joined(separator: ",")
    XCTAssertEqual(WebKitFavicon.links(in: "[\(many)]")?.count, WebKitFavicon.maxLinks)
    XCTAssertEqual(WebKitFavicon.links(in: "[]"), [])
    XCTAssertNil(WebKitFavicon.links(in: "{\"a\":1}"))
  }
}
