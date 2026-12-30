import XCTest
@testable import DewCore

/// The WebKit pages' user agent (`SafariShapedUserAgent`).
final class SafariShapedUserAgentTests: XCTestCase {
  func testSafariShapedUserAgent() {
    XCTAssertEqual(SafariShapedUserAgent.applicationName(safariVersion: "26.1"), "Version/26.1 Safari/605.1.15")
    XCTAssertEqual(SafariShapedUserAgent.applicationName(safariVersion: "18.6.1", webKitToken: "605.1.15"), "Version/18.6.1 Safari/605.1.15")
    for bad in [nil, "", "26", "26.x", "1.2", "26.1.2.3", "26.1 beta", "100.0"] as [String?] {
      XCTAssertNil(SafariShapedUserAgent.applicationName(safariVersion: bad), "\(bad ?? "nil"): the stock user agent")
    }
    let stock = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)"
    XCTAssertEqual(SafariShapedUserAgent.webKitToken(inUserAgent: stock), "605.1.15")
    XCTAssertNil(SafariShapedUserAgent.webKitToken(inUserAgent: "Mozilla/5.0"))
    XCTAssertFalse((SafariShapedUserAgent.applicationName(safariVersion: "26.1") ?? "").contains("Dew"), "no Dew token")
  }
}
