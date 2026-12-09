import XCTest
@testable import DewCore

/// The top bar's address ("Show website address") shows a port that isn't the scheme's own with its host.
final class AddressHostTests: XCTestCase {
  func testPortShownWithTheHostUnlessItIsTheSchemesOwn() {
    let rows: [(String, String)] = [
      ("http://127.0.0.1:8080/terms.html", "127.0.0.1:8080"),
      ("http://localhost:3000", "localhost:3000"),
      ("http://[::1]:8080/", "[::1]:8080"),
      ("http://[::1]/", "[::1]"),
      ("https://example.com/", "example.com"),
      ("https://example.com:443/", "example.com"),
      ("http://example.com:80/", "example.com"),
      ("https://example.com:80/", "example.com:80"),
      ("http://example.com:443/", "example.com:443"),
      ("file:///Users/me/a.html", ""),
    ]
    for (address, shown) in rows {
      let comps = URLComponents(url: URL(string: address)!, resolvingAgainstBaseURL: false)!
      XCTAssertEqual(AddressHost.text(comps), shown, address)
    }
  }

  /// The rest of the address, decoded as it's shown, keeps a line break in it percent-encoded: on one line.
  func testLineBreaksInTheShownAddressStayEncoded() {
    let rows: [(String, query: String?, path: String)] = [
      ("https://example.com/page?q=one%3D%0Atwo%2B%0Athree&n=2", "q=one=%0Atwo+%0Athree&n=2", "/page"),
      ("https://example.com/a%0Db/c?x=%0D%0A", "x=%0D%0A", "/a%0Db/c"),
      ("https://example.com/?x=a%0Bb%0Cc", "x=a%0Bb%0Cc", "/"),
      ("https://example.com/?x=a%E2%80%A8b%E2%80%A9c", "x=a%E2%80%A8b%E2%80%A9c", "/"),
      ("https://example.com/caf%C3%A9?q=a%20b%2Bc", "q=a b+c", "/café"),
    ]
    for row in rows {
      let comps = URLComponents(url: URL(string: row.0)!, resolvingAgainstBaseURL: false)!
      XCTAssertEqual(comps.query.map(AddressHost.oneLine), row.query, row.0)
      XCTAssertEqual(AddressHost.oneLine(comps.path), row.path, row.0)
    }
  }
}
