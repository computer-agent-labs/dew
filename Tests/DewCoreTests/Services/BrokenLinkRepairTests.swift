import JavaScriptCore
import XCTest
@testable import DewCore

/// The broken-link repair script (`BrokenLinkRepair`), run in JavaScriptCore. JavaScriptCore has no `URL`: a stand-in
/// trims the address and refuses a host with an escape, a backslash, a quote or a space, as Chromium does for the
/// addresses repaired here.
@MainActor
final class BrokenLinkRepairTests: XCTestCase {
  private static let urlStandIn = """
    function URL(s, base) {
      s = String(s).trim();
      var m = /^(https?):\\/\\/([^\\/?#]*)(.*)$/i.exec(s);
      if (!m) { if (base && !/^[a-z]+:/i.test(s)) { this.href = base; return; } throw new TypeError('Invalid URL'); }
      if (m[2] === '' || /[%\\\\" ]/.test(m[2])) throw new TypeError('Invalid URL');
      this.href = m[1].toLowerCase() + '://' + m[2].toLowerCase() + (m[3] === '' ? '/' : m[3]);
    }
    """

  private func repair(_ href: String) -> String? {
    let js = JSContext()!
    js.evaluateScript(Self.urlStandIn)
    js.evaluateScript("var repair = \(BrokenLinkRepair.repairFunction);")
    XCTAssertNil(js.exception, js.exception?.toString() ?? "")
    js.setObject(href, forKeyedSubscript: "href" as NSString)
    let value = js.evaluateScript("repair(href, 'https://forum.example.com/posts/1')")!
    return value.isNull ? nil : value.toString()
  }

  /// A forum's link (a post's "Learn more at: site.test"), and the same junk before a path or with other escapes.
  func testJunkAfterTheSitesNameIsDropped() {
    XCTAssertEqual(repair("http://www.site.test%5C"), "http://www.site.test/")
    XCTAssertEqual(repair("http://www.site.test%5c/about?ref=bf#team"), "http://www.site.test/about?ref=bf#team")
    XCTAssertEqual(repair("  https://example.com%5C%22"), "https://example.com/")
    XCTAssertEqual(repair("http://127.0.0.1:8765%5C/popup/child.html"), "http://127.0.0.1:8765/popup/child.html")
  }

  func testOtherLinksAreLeftAsThePageWroteThem() {
    XCTAssertNil(repair("http://www.site.test/"), "valid")
    XCTAssertNil(repair("/company/1"), "relative")
    XCTAssertNil(repair("javascript:void(0)"), "not a written-out http(s) address")
    XCTAssertNil(repair("http://www.exa%5Cmple.com"), "letters after the junk: which site is meant isn't clear")
    XCTAssertNil(repair("http://localhost%5C"), "no dot: not a site's name")
    XCTAssertNil(repair("http://%5Cwww.site.test"), "junk first")
    XCTAssertNil(repair("http://www.site.test%ZZ"), "not an escape")
    XCTAssertNil(repair("http://example.com%5C例"), "a letter after the junk, in any script")
  }

  /// The page script: valid where no page APIs exist, listens before the page (capture, on the window) to a click, a
  /// middle-click and a right-click, and repairs the link a person's event went through, or the link a script's click landed on.
  func testTheScriptRepairsTheClickedLink() {
    let js = JSContext()!
    js.evaluateScript(Self.urlStandIn)
    js.evaluateScript("""
      var window = this, listeners = {};
      window.addEventListener = function (type, fn, capture) { listeners[type] = { fn: fn, capture: capture }; };
      function Link(href) { this.localName = 'a'; this.attrs = { href: href }; this.baseURI = 'https://forum.example.com/posts/1'; }
      Link.prototype.getAttribute = function (n) { return n in this.attrs ? this.attrs[n] : null; };
      Link.prototype.setAttribute = function (n, v) { this.attrs[n] = v; };
      var span = { localName: 'span', getAttribute: function () { return null; } };
      """)
    js.evaluateScript(BrokenLinkRepair.userScript.source)
    js.evaluateScript(BrokenLinkRepair.userScript.source)   // a second run (a frame's script again) adds nothing
    XCTAssertNil(js.exception, js.exception?.toString() ?? "")
    for type in ["click", "auxclick", "contextmenu"] {
      XCTAssertEqual(js.evaluateScript("listeners['\(type)'] && listeners['\(type)'].capture")?.toBool(), true, type)
    }
    js.evaluateScript("""
      var broken = new Link('http://www.site.test%5C'), good = new Link('/company/1');
      var scriptedOnLink = new Link('http://www.site.test%5C'), scriptedInside = new Link('http://www.site.test%5C');
      var noPath = function () { throw new Error('a script click builds no path'); };
      var pathsBuilt = 0, pathThroughLink = function () { pathsBuilt++; return [span, scriptedInside, window]; };
      listeners.click.fn({ isTrusted: true, target: span, composedPath: function () { return [span, broken, window]; } });
      listeners.auxclick.fn({ isTrusted: true, target: good, composedPath: function () { return [good, window]; } });
      listeners.click.fn({ isTrusted: false, target: scriptedOnLink, composedPath: noPath });
      listeners.click.fn({ isTrusted: false, target: span, composedPath: pathThroughLink });
      """)
    XCTAssertNil(js.exception, js.exception?.toString() ?? "")
    XCTAssertEqual(js.evaluateScript("broken.attrs.href")?.toString(), "http://www.site.test/")
    XCTAssertEqual(js.evaluateScript("good.attrs.href")?.toString(), "/company/1")
    XCTAssertEqual(js.evaluateScript("scriptedOnLink.attrs.href")?.toString(), "http://www.site.test/",
                   "a script's click dispatched on the link itself (a card's handler, a keyboard-link extension) is repaired")
    XCTAssertEqual(js.evaluateScript("scriptedInside.attrs.href")?.toString(), "http://www.site.test%5C",
                   "a script's click elsewhere leaves the links along its path as the page wrote them")
    XCTAssertEqual(js.evaluateScript("pathsBuilt")?.toInt32(), 0, "a script's click builds no path")
    XCTAssertEqual(BrokenLinkRepair.userScript.injectionTime, .documentStart)
    XCTAssertTrue(BrokenLinkRepair.userScript.allFrames)
  }
}
