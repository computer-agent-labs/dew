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
}
