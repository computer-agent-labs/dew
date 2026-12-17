import XCTest
@testable import DewCore

/// HTTPS-First on WebKit pages (`HttpsFirst`): the same addresses as on Chromium pages are tried over https first, and
/// the same failures of that try are the insecure-site warning.
final class HttpsFirstTests: XCTestCase {
  func testWhichAddressesAreTriedOverHttpsFirst() {
    let rows: [(String, String, Bool, String)] = [
      ("http://http.badssl.com/", "GET", true, "a public name"),
      ("http://neverssl.com:80/a?b", "GET", true, "http's own port"),
      ("http://WWW.Example.COM./", "GET", true, "case and a trailing dot"),
      ("http://93.184.215.14/", "GET", true, "a public IPv4 address"),
      ("https://example.com/", "GET", false, "already https"),
      ("http://example.com/", "POST", false, "a sent form"),
      ("http://example.com:8080/", "GET", false, "a port of its own"),
      ("http://localhost/", "GET", false, "localhost"),
      ("http://app.localhost/", "GET", false, "under localhost"),
      ("http://printer.local/", "GET", false, ".local"),
      ("http://site.test/", "GET", false, ".test"),
      ("http://wiki.internal/", "GET", false, ".internal"),
      ("http://router/", "GET", false, "one word"),
      ("http://router.lan/", "GET", false, "no known public suffix: only this network answers to it"),
      ("http://jenkins.corp/", "GET", false, "no known public suffix (.corp)"),
      ("http://nas.home/", "GET", false, "no known public suffix (.home)"),
      ("http://shop.example.co.uk/", "GET", true, "a two-label public suffix"),
      ("http://bücher.example/", "GET", false, "an IDN name with no known public suffix"),
      ("http://bücher.de/", "GET", true, "an IDN name under a known suffix"),
      ("http://127.0.0.1/", "GET", false, "loopback"),
      ("http://10.0.0.1/", "GET", false, "private 10/8"),
      ("http://172.20.1.1/", "GET", false, "private 172.16/12"),
      ("http://172.32.1.1/", "GET", true, "just past 172.16/12"),
      ("http://192.168.1.1/", "GET", false, "private 192.168/16"),
      ("http://169.254.1.1/", "GET", false, "link-local"),
      ("http://100.64.0.1/", "GET", false, "shared address space"),
      ("http://[::1]/", "GET", false, "IPv6 loopback"),
      ("http://[fd00::1]/", "GET", false, "IPv6 unique-local"),
      ("http://[fe80::1]/", "GET", false, "IPv6 link-local"),
      ("http://[2606:4700::1111]/", "GET", true, "a public IPv6 address"),
      ("file:///tmp/a.html", "GET", false, "not http"),
    ]
    for (address, method, upgrades, why) in rows {
      XCTAssertEqual(HttpsFirst.upgrades(URL(string: address)!, method: method), upgrades, "\(address): \(why)")
    }
  }

  func testAFailureThatSaysNothingAboutTheSiteIsItsOwnCard() {
    // Chromium's net codes, as a WebKit page's errors map to them (`WebKitBrowserHandle.loadError`).
    for code in [-105, -137, -21, -106, -109] { XCTAssertFalse(HttpsFirst.warns(afterFailure: code), "\(code)") }
    for code in [-2, -101, -102, -107, -118, -200, -202] { XCTAssertTrue(HttpsFirst.warns(afterFailure: code), "\(code)") }
  }
}
