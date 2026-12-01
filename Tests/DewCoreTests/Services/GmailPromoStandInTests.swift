import JavaScriptCore
import XCTest
@testable import DewCore

/// Dew's answer to Gmail's promo request (`GmailPromoStandIn`), run in JavaScriptCore over a stand-in `XMLHttpRequest`
/// whose requests end when the test says: refused (status 0, as a blocker's refusal reaches the page), answered, aborted.
final class GmailPromoStandInTests: XCTestCase {
  private static let promo = "https://mail-ads.google.com/mail/u/0/adsfe/main_jspb?rt=r&client=1&pt=2"

  private func context() -> JSContext {
    let js = JSContext()!
    js.exceptionHandler = { _, exception in XCTFail("JS: \(exception?.toString() ?? "?")") }
    js.evaluateScript("""
      var window = this, seen = [];
      function XMLHttpRequest() { this.readyState = 0; this.status = 0; this.statusText = ''; this.responseText = ''; this.response = '';
        this.responseType = ''; this.onreadystatechange = null; }
      XMLHttpRequest.prototype.open = function (method, url) { this.readyState = 1; };
      XMLHttpRequest.prototype.send = function (body) {};
      XMLHttpRequest.prototype.abort = function () { this.readyState = 4; this.status = 0; this.onreadystatechange && this.onreadystatechange({}); };
      XMLHttpRequest.prototype.getResponseHeader = function (name) { return name.toLowerCase() === 'content-type' ? 'text/real' : null; };
      // How a request ends, as the browser would tell it.
      function refuse(xhr) { xhr.readyState = 4; xhr.status = 0; xhr.onreadystatechange && xhr.onreadystatechange({}); }
      function answer(xhr, text) { xhr.readyState = 4; xhr.status = 200; xhr.responseText = text; xhr.response = text; xhr.onreadystatechange && xhr.onreadystatechange({}); }
      // Gmail's side: open, a handler in onreadystatechange, send; what the handler sees at readyState 4.
      function request(method, url, body, options) {
        options = options || {};
        var xhr = new XMLHttpRequest();
        if (options.responseType) xhr.responseType = options.responseType;
        var handler = function () { if (xhr.readyState === 4) seen.push({ status: xhr.status, text: xhr.responseText,
          response: xhr.response, type: xhr.getResponseHeader('Content-Type') }); };
        if (!options.listenerOnly) xhr.onreadystatechange = handler;
        xhr.open(method, url, true);
        xhr.send(body);
        if (options.handlerAfterSend) xhr.onreadystatechange = handler;
        return xhr;
      }
      """)
    js.evaluateScript(GmailPromoStandIn.source)
    return js
  }

  private func last(_ js: JSContext) -> [String: Any] {
    js.evaluateScript("seen[seen.length - 1]").toDictionary() as? [String: Any] ?? [:]
  }

  func testARefusedPromoRequestGetsAnEmptyReplyAtItsOwnField() {
    let js = context()
    // Gmail's two promo requests: the startup one (its message at field 5) and the refresh (field 1).
    for (body, reply) in [("[null,null,null,null,null,[\"x\",1]]", "[null,null,null,null,null,[]]"), ("[null,[\"x\"],2]", "[null,[]]")] {
      js.evaluateScript("refuse(request('POST', '\(Self.promo)', '\(body)'))")
      let seen = last(js)
      XCTAssertEqual(seen["status"] as? Int, 200, body)
      XCTAssertEqual(seen["text"] as? String, reply, body)
      XCTAssertEqual(seen["type"] as? String, "application/json; charset=utf-8", body)
    }
    js.evaluateScript("refuse(request('POST', '//mail-ads.google.com/mail/u/3/adsfe/main_jspb', '[1]', { responseType: 'json' }))")
    XCTAssertEqual(last(js)["status"] as? Int, 200, "another account, an address without its scheme")
    XCTAssertEqual(js.evaluateScript("JSON.stringify(seen[seen.length - 1].response)").toString(), "[[]]", "parsed for a JSON response type")
  }

  func testEverythingElseIsGmailsOwn() {
    let js = context()
    js.evaluateScript("answer(request('POST', '\(Self.promo)', '[null,[1]]'), '[null,[\"real\"]]')")
    XCTAssertEqual(last(js)["text"] as? String, "[null,[\"real\"]]", "a promo request that isn't refused keeps Google's reply")
    XCTAssertEqual(last(js)["type"] as? String, "text/real")
    let untouched: [(String, String)] = [
      ("request('POST', '\(Self.promo)', '[null,[1]]').abort()", "aborted (Gmail's own timeout)"),
      ("refuse(request('GET', '\(Self.promo)', null))", "not a POST"),
      ("refuse(request('POST', 'https://mail-ads.google.com/mail/u/0/adsfe/other_jspb', '[1]'))", "another path"),
      ("refuse(request('POST', 'https://mail-ads.google.com.evil.test/mail/u/0/adsfe/main_jspb', '[1]'))", "another host"),
      ("refuse(request('POST', 'http://mail-ads.google.com/mail/u/0/adsfe/main_jspb', '[1]'))", "not https"),
      ("refuse(request('POST', 'https://mail.google.com/sync/u/0/i/s', '[1]'))", "Gmail's own requests"),
      ("refuse(request('POST', '\(Self.promo)', 'not json'))", "a body that isn't JSON"),
      ("refuse(request('POST', '\(Self.promo)', '{\"a\":1}'))", "a body that isn't an array"),
      ("refuse(request('POST', '\(Self.promo)', '[null,null]'))", "an empty message"),
      ("refuse(request('POST', '\(Self.promo)', '[1]', { responseType: 'arraybuffer' }))", "a binary response type"),
      ("refuse(request('POST', '\(Self.promo)', '[1]', { handlerAfterSend: true }))", "a handler set after send"),
    ]
    for (code, why) in untouched {
      js.evaluateScript(code)
      XCTAssertEqual(last(js)["status"] as? Int, 0, why)
    }
    js.evaluateScript("var x = request('POST', '\(Self.promo)', '[1]', { listenerOnly: true }); refuse(x)")
    XCTAssertEqual(js.evaluateScript("x.status").toInt32(), 0, "a request Gmail doesn't listen to through onreadystatechange")
  }

  func testOneRequestIsAnsweredOnce() {
    let js = context()
    js.evaluateScript("var x = request('POST', '\(Self.promo)', '[1]'); refuse(x); refuse(x)")
    XCTAssertEqual(js.evaluateScript("seen.length").toInt32(), 2)
    XCTAssertEqual(js.evaluateScript("seen[1].status").toInt32(), 200, "what it was told stays put")
    // The same object opened again for another request: the browser's answers, not the stand-in's.
    js.evaluateScript("x.open('POST', 'https://mail.google.com/sync/u/0/i/s'); x.send('[1]'); x.readyState = 4; x.status = 404; x.responseText = 'no'")
    XCTAssertEqual(js.evaluateScript("x.status").toInt32(), 404)
    XCTAssertEqual(js.evaluateScript("x.responseText").toString(), "no")
    XCTAssertEqual(js.evaluateScript("x.getResponseHeader('Content-Type')").toString(), "text/real")
  }

  func testRunningTwiceWrapsOnce() {
    let js = context()
    js.evaluateScript("var wrapped = [XMLHttpRequest.prototype.open, XMLHttpRequest.prototype.send, XMLHttpRequest.prototype.abort];")
    js.evaluateScript(GmailPromoStandIn.source)
    XCTAssertEqual(js.evaluateScript("""
      wrapped[0] === XMLHttpRequest.prototype.open && wrapped[1] === XMLHttpRequest.prototype.send && wrapped[2] === XMLHttpRequest.prototype.abort
      """).toBool(), true)
    js.evaluateScript("refuse(request('POST', '\(Self.promo)', '[1]'))")
    XCTAssertEqual(last(js)["text"] as? String, "[[]]")
  }

  func testOnWithAnyAdBlockerOnlyOnGmailBeforeItsScripts() {
    XCTAssertTrue(GmailPromoStandIn.applies(adBlocker: ExtensionDefaults.builtIn), "Dew's ad blocker")
    XCTAssertTrue(GmailPromoStandIn.applies(adBlocker: "cjpalhdlnbpafiamejdnhcphjbkeiagm"), "another extension picked as the ad blocker")
    XCTAssertFalse(GmailPromoStandIn.applies(adBlocker: ExtensionDefaults.off), "None")
    let script = GmailPromoStandIn.userScript
    XCTAssertEqual(script.matches, ["https://mail.google.com/*"])
    XCTAssertEqual(script.injectionTime, .documentStart)
    XCTAssertFalse(script.allFrames)
  }
}
