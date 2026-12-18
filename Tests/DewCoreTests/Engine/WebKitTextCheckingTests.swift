import WebKit
import XCTest
@testable import DewCore

/// WebKit pages' spelling (`WebKitTextChecking`): as Safari's pages have it.
final class WebKitTextCheckingTests: XCTestCase {
  @MainActor func testPagesDontCapitalizeAndAutomaticCorrectionFollowsTheMac() throws {
    let configuration = WKWebViewConfiguration()
    let key = WebKitTextChecking.initialCapitalizationKey
    guard configuration.responds(to: NSSelectorFromString("_setInitialCapitalizationEnabled:")) else {
      throw XCTSkip("this WebKit has no initial capitalization setting")
    }
    XCTAssertEqual(configuration.value(forKey: key) as? Bool, true, "WebKit capitalizes unless told otherwise")
    WebKitTextChecking.prepare(configuration)
    XCTAssertEqual(configuration.value(forKey: key) as? Bool, false, "no capital letter, so no bubble takes the next click")
    // A page keeps the setting: its own configuration is a copy of the one it's made with.
    let page = WKWebView(frame: .zero, configuration: configuration)
    XCTAssertEqual(page.configuration.value(forKey: key) as? Bool, false)

    // Automatic correction isn't registered: with no value, WebKit follows the Mac's setting, as Safari's pages do.
    // Underlining while typing is (WebKit's own default is off).
    XCTAssertNil(WebKitTextChecking.registeredDefaults["WebAutomaticSpellingCorrectionEnabled"])
    XCTAssertEqual(WebKitTextChecking.registeredDefaults[WebKitTextChecking.continuousSpellCheckingKey], true)
  }
}
