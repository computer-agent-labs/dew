import JavaScriptCore
import XCTest
@testable import DewCore

/// What each rule becomes for WebKit (`WebKitRuleGuard`), and what the result matches: WebKit ignores a site list beside
/// a regex, so a rule that names its sites only there must not reach WebKit as "this regex on every site".
final class WebKitRuleGuardTests: XCTestCase {
  private func context() -> JSContext {
    let js = JSContext()!
    js.exceptionHandler = { _, exception in XCTFail("JS: \(exception?.toString() ?? "?")") }
    js.evaluateScript(WebKitRuleGuard.source)
    return js
  }

  /// `dewRuleGuard.one(rule, limit, unsupported)` as JSON.
  private func one(_ js: JSContext, _ rule: String, limit: Int = WebKitRuleGuard.foldLimit, unsupported: [String] = []) -> [String: Any] {
    js.setObject(Dictionary(uniqueKeysWithValues: unsupported.map { ($0, true) }), forKeyedSubscript: "dewUnsupported" as NSString)
    let text = js.evaluateScript("JSON.stringify(dewRuleGuard.one(\(rule), \(limit), dewUnsupported))")?.toString() ?? "{}"
    return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
  }

  /// Whether the regex a rule now has matches `url`, as a browser reads it (case-insensitive unless the rule says).
  private func matches(_ js: JSContext, _ regex: String, _ url: String) -> Bool {
    js.setObject(regex, forKeyedSubscript: "dewRegex" as NSString)
    js.setObject(url, forKeyedSubscript: "dewURL" as NSString)
    return js.evaluateScript("new RegExp(dewRegex, 'i').test(dewURL)")?.toBool() ?? false
  }

  private func domains(_ n: Int) -> String {
    "[" + (0..<n).map { "\"d\($0).example\"" }.joined(separator: ",") + "]"
  }

  func testEachKindOfRuleAndWhatItMatchesAfter() {
    let js = context()
    struct Row {
      let name: String
      let rule: String
      var limit = WebKitRuleGuard.foldLimit
      let kind: String
      /// Addresses the new regex must match, and must not (a rule with no regex left: none).
      var yes: [String] = []
      var no: [String] = []
    }
    let rows: [Row] = [
      Row(name: "a block on any address of one site: folded, that site's addresses",
          rule: #"{"id":1,"action":{"type":"block"},"condition":{"regexFilter":"^https?://","requestDomains":["a.example"]}}"#,
          kind: "folded",
          yes: ["https://a.example/", "http://cdn.a.example/x.js"], no: ["https://b.example/", "https://a.example.b.example/"]),
      Row(name: "a block on one site whose regex ends with its host: folded, its hosts only, not a longer host that starts with it",
          rule: #"{"id":40,"action":{"type":"block"},"condition":{"regexFilter":"^https?://[^/]+","requestDomains":["site.com"]}}"#,
          kind: "folded",
          yes: ["https://site.com/", "https://site.com", "http://www.site.com:8080/a?b", "https://site.com#x"],
          no: ["https://site.com.evil.net/", "https://site.comics.org/", "https://evil.net/?site.com"]),
      Row(name: "a blocker's strict block on one site: folded, the address still copied",
          rule: #"{"id":2,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/strict.html#\\0"}},"condition":{"regexFilter":"^https?://.*","requestDomains":["bad.example"],"resourceTypes":["main_frame"]}}"#,
          kind: "folded",
          yes: ["https://bad.example/", "http://www.bad.example:8080/a?b"],
          no: ["https://good.example/", "https://bad.example.good.example/", "https://notbad.example/"]),
      Row(name: "a blocker's strict block on a few sites: split, one rule per site (no `a|b` on WebKit)",
          rule: #"{"id":3,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/strict.html#\\0"}},"condition":{"regexFilter":"^https?:\/\/.*","requestDomains":["bad.example","worse.example"]}}"#,
          kind: "split"),
      Row(name: "a blocker's strict block on thousands of sites: the list alone, the same page without the address",
          rule: #"{"id":19,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/strict.html#\\0"}},"condition":{"regexFilter":"^https?://.*","requestDomains":\#(domains(2000))}}"#,
          kind: "rewritten"),
      Row(name: "a path on any site of two sites: split, one rule per site (no `a|b` on WebKit)",
          rule: #"{"id":4,"action":{"type":"block"},"condition":{"regexFilter":"[a-z]+://[^/?]*\\/collect","requestDomains":["track.example","t2.example"]}}"#,
          kind: "split"),
      Row(name: "a path on any site of more sites than a rule is split into: left out",
          rule: #"{"id":18,"action":{"type":"block"},"condition":{"regexFilter":"[a-z]+://[^/?]*\\/collect","requestDomains":\#(domains(51))}}"#,
          kind: "leftOut"),
      Row(name: "a path on any site of one site: folded",
          rule: #"{"id":5,"action":{"type":"block"},"condition":{"regexFilter":"[a-z]+://[^/?]*\\/collect","requestDomains":["track.example"]}}"#,
          kind: "folded",
          yes: ["https://track.example/collect", "https://eu.track.example/collect?x=1"],
          no: ["https://shop.example/collect", "https://track.example/page", "https://shop.example/?u=https://track.example/collect"]),
      Row(name: "an unanchored file name with `a|b`: left out (WebKit has no `a|b`; a prefix wouldn't cover the other side)",
          rule: #"{"id":20,"action":{"type":"redirect","redirect":{"extensionPath":"/s/ga.js"}},"condition":{"regexFilter":"/analytics\\.js(?:\\?.*|#.*|$)","requestDomains":["stats.example"]}}"#,
          kind: "leftOut"),
      Row(name: "a file name not starting with a slash: folded after a `/`, `?` or `#`, never running on into another host",
          rule: #"{"id":21,"action":{"type":"block"},"condition":{"regexFilter":"ads\\.js","requestDomains":["stats.example"]}}"#,
          kind: "folded",
          yes: ["https://stats.example/lib/ads.js", "https://cdn.stats.example/ads.js"],
          no: ["https://stats.exampleads.js/", "https://other.example/ads.js"]),
      Row(name: "a path regex whose redirect copies group 7: left out (the fold's groups would move it past 9, which a substitution can't name)",
          rule: #"{"id":23,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/\\7"}},"condition":{"regexFilter":"\\/(a)(b)(c)(d)(e)(f)([a-z]+)\\.js","requestDomains":["stats.example"]}}"#,
          kind: "leftOut"),
      Row(name: "a `^.*` regex: folded as an unanchored one",
          rule: #"{"id":22,"action":{"type":"block"},"condition":{"regexFilter":"^.*\\/offer\\.php\\?n=","requestDomains":["shop.example"]}}"#,
          kind: "folded",
          yes: ["https://shop.example/a/offer.php?n=1"], no: ["https://other.example/offer.php?n=1"]),
      Row(name: "an unanchored file name on one site: folded",
          rule: #"{"id":6,"action":{"type":"redirect","redirect":{"extensionPath":"/s/ga.js"}},"condition":{"regexFilter":"/analytics\\.js","requestDomains":["stats.example"]}}"#,
          kind: "folded",
          yes: ["https://www.stats.example/analytics.js", "https://stats.example/lib/analytics.js?v=2"],
          no: ["https://shop.example/analytics.js"]),
      Row(name: "a regex naming its site, its list long: kept",
          rule: #"{"id":7,"action":{"type":"block"},"condition":{"regexFilter":"^https?:\\/\\/fdts\\.shop-example\\.de\\/[a-z0-9]{13,18}\\.js\\?","requestDomains":\#(domains(150))}}"#,
          kind: "kept"),
      Row(name: "a regex naming only a top-level domain, its list long: left out",
          rule: #"{"id":8,"action":{"type":"block"},"condition":{"regexFilter":"^https?:\\/\\/[a-z]{8,15}\\.com\\/$","requestDomains":\#(domains(150))}}"#,
          kind: "leftOut"),
      Row(name: "the same, its list short and fitting the pattern: folded without subdomains",
          rule: #"{"id":9,"action":{"type":"block"},"condition":{"regexFilter":"^https?:\\/\\/[a-z]{8,15}\\.com\\/$","requestDomains":["abcdefgh.com"]}}"#,
          kind: "folded",
          yes: ["https://abcdefgh.com/"], no: ["https://www.abcdefgh.com/", "https://facebook.com/"]),
      Row(name: "a list that doesn't fit the regex's host: not folded, kept as it names its site",
          rule: #"{"id":10,"action":{"type":"block"},"condition":{"regexFilter":"^https:\\/\\/[a-z]+\\.cdn-example\\.com\\/","requestDomains":["other.example"]}}"#,
          kind: "kept"),
      Row(name: "a regex with pages excepted: untouched (WebKit keeps the exceptions)",
          rule: #"{"id":15,"action":{"type":"block"},"condition":{"regexFilter":"\\/ads\\/","excludedInitiatorDomains":["ok.example"]}}"#,
          kind: "none"),
      Row(name: "a path on one site with pages excepted: folded, the exceptions kept",
          rule: #"{"id":16,"action":{"type":"block"},"condition":{"regexFilter":"[a-z]+://[^/?]*\\/ads\\/","requestDomains":["ads.example"],"excludedInitiatorDomains":["ok.example"]}}"#,
          kind: "folded", yes: ["https://ads.example/ads/x.js"], no: ["https://other.example/ads/x.js"]),
      Row(name: "a regex on initiator sites with sites excepted: untouched (WebKit keeps both)",
          rule: #"{"id":17,"action":{"type":"block"},"condition":{"regexFilter":"\\/ads\\/","initiatorDomains":["a.example"],"excludedRequestDomains":["ok.example"]}}"#,
          kind: "none"),
      Row(name: "a regex with only sites excepted: untouched (WebKit keeps the exceptions)",
          rule: #"{"id":11,"action":{"type":"block"},"condition":{"regexFilter":"\\/ads\\/","excludedRequestDomains":["ok.example"]}}"#,
          kind: "none"),
      Row(name: "a regex with initiator sites only: untouched (WebKit keeps them)",
          rule: #"{"id":12,"action":{"type":"block"},"condition":{"regexFilter":"\\/ads\\/","initiatorDomains":["a.example"]}}"#,
          kind: "none"),
      Row(name: "a site list without a regex: untouched",
          rule: #"{"id":13,"action":{"type":"block"},"condition":{"urlFilter":"||ads.example^","requestDomains":["a.example"]}}"#,
          kind: "none"),
    ]
    for row in rows {
      let out = one(js, row.rule, limit: row.limit)
      XCTAssertEqual(out["kind"] as? String, row.kind, row.name)
      let rule = out["rule"] as? [String: Any]
      let condition = rule?["condition"] as? [String: Any] ?? [:]
      if row.kind == "folded" {
        XCTAssertNil(condition["requestDomains"], "\(row.name): no site list beside the regex")
      }
      if row.kind == "folded" {
        // Every other condition stays (WebKit keeps them).
        let input = (try? JSONSerialization.jsonObject(with: Data(row.rule.utf8))) as? [String: Any]
        let before = input?["condition"] as? [String: Any] ?? [:]
        for key in before.keys where key != "requestDomains" && key != "regexFilter" {
          XCTAssertNotNil(condition[key], "\(row.name): its \(key) kept")
        }
      }
      if row.kind == "rewritten" {
        // The list alone: no regex, and no anchored urlFilter (beside one, WebKit never matches the rule).
        XCTAssertNil(condition["regexFilter"], row.name)
        XCTAssertNotNil(condition["requestDomains"], row.name)
        XCTAssertFalse((condition["urlFilter"] as? String)?.hasPrefix("|") == true, row.name)
        XCTAssertEqual(((rule?["action"] as? [String: Any])?["redirect"] as? [String: Any])?["url"] as? String, "https://x.example/strict.html#", row.name)
      }
      if row.kind == "leftOut" { XCTAssertNil(rule, row.name) }
      guard let regex = condition["regexFilter"] as? String else { continue }
      for url in row.yes { XCTAssertTrue(matches(js, regex, url), "\(row.name): matches \(url) (\(regex))") }
      for url in row.no { XCTAssertFalse(matches(js, regex, url), "\(row.name): doesn't match \(url) (\(regex))") }
    }
  }

  func testRedirectsKeepWhatTheyCopy() {
    let js = context()
    // The whole address, as a strict block copies it: the same after the fold.
    let strict = one(js, #"{"id":1,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/s.html#\\0"}},"condition":{"regexFilter":"^https?://.*","requestDomains":["bad.example"]}}"#)
    let strictRule = strict["rule"] as? [String: Any]
    XCTAssertEqual(((strictRule?["action"] as? [String: Any])?["redirect"] as? [String: Any])?["regexSubstitution"] as? String, "https://x.example/s.html#\\0")
    // Two sites: each piece copies the whole address too.
    let long = one(js, #"{"id":2,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/s.html#\\0"}},"condition":{"regexFilter":"^https?://.*","requestDomains":["bad.example","b.example"]}}"#, limit: 1)
    for piece in long["rules"] as? [[String: Any]] ?? [] {
      XCTAssertEqual(((piece["action"] as? [String: Any])?["redirect"] as? [String: Any])?["regexSubstitution"] as? String, "https://x.example/s.html#\\0")
    }
    XCTAssertEqual((long["rules"] as? [Any])?.count, 2)
    // A regex that ends with its host: `\0` is the scheme and host alone, so it isn't folded (the fold would copy the
    // path and query too). Nor is it kept: nothing bounds its host, so on WebKit it would also run on
    // `site.com.evil.net`. Left out. The same for a site's name unanchored, which matches anywhere in an address.
    for (regex, other) in [(#"^https://site\\.com"#, "https://site.com.evil.net/"), (#"site\\.com"#, "https://evil.net/?site.com")] {
      let hostOnly = one(js, #"{"id":7,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/?from=\\0"}},"condition":{"regexFilter":"\#(regex)","requestDomains":["site.com"]}}"#)
      XCTAssertEqual(hostOnly["kind"] as? String, "leftOut", "\(regex): \(hostOnly)")
      XCTAssertNil(hostOnly["rule"] as? [String: Any], "\(regex): written, it would also match \(other)")
    }
    // Any address, matched only to the scheme: `\0` is `https://` alone, so no rewrite for the sites keeps it, and the
    // regex names no site, so the rule isn't written (as written, WebKit would run it on every site).
    for limit in [WebKitRuleGuard.foldLimit, 0] {
      let schemeOnly = one(js, #"{"id":8,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/?from=\\0"}},"condition":{"regexFilter":"^https://","requestDomains":["site.com","b.example"]}}"#, limit: limit)
      XCTAssertEqual(schemeOnly["kind"] as? String, "leftOut", "limit \(limit): \(schemeOnly)")
    }
    // A group after the host keeps its place in the substitution; a group inside the host can't be folded.
    let after = one(js, #"{"id":3,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/\\2"}},"condition":{"regexFilter":"^https?:\\/\\/([a-z]+)\\.cdn-example\\.net\\/(.*)","requestDomains":["img.cdn-example.net"]}}"#)
    XCTAssertEqual(after["kind"] as? String, "folded")
    let afterRule = after["rule"] as? [String: Any]
    let substitution = ((afterRule?["action"] as? [String: Any])?["redirect"] as? [String: Any])?["regexSubstitution"] as? String ?? ""
    let regex = (afterRule?["condition"] as? [String: Any])?["regexFilter"] as? String ?? ""
    js.setObject(regex, forKeyedSubscript: "dewRegex" as NSString)
    let group = substitution.replacingOccurrences(of: "https://x.example/\\", with: "")
    XCTAssertEqual(js.evaluateScript("new RegExp(dewRegex, 'i').exec('https://img.cdn-example.net/a/b.png')[\(group)]")?.toString(), "a/b.png",
                   "\(regex) → \(substitution)")
    let inHost = one(js, #"{"id":4,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/\\1"}},"condition":{"regexFilter":"^https?:\\/\\/([a-z]+)\\.cdn-example\\.net\\/(.*)","requestDomains":["img.cdn-example.net"]}}"#)
    XCTAssertEqual(inHost["kind"] as? String, "kept")
    // A path regex's group, prefixed with the site: its number moves up by the prefix's groups.
    let path = one(js, #"{"id":5,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/\\1.webp"}},"condition":{"regexFilter":"\\/img\\/([a-z]+)\\.png","requestDomains":["pics.example"]}}"#)
    XCTAssertEqual(path["kind"] as? String, "folded")
    let pathRule = path["rule"] as? [String: Any]
    let pathRegex = (pathRule?["condition"] as? [String: Any])?["regexFilter"] as? String ?? ""
    let pathSub = ((pathRule?["action"] as? [String: Any])?["redirect"] as? [String: Any])?["regexSubstitution"] as? String ?? ""
    js.setObject(pathRegex, forKeyedSubscript: "dewRegex" as NSString)
    let n = pathSub.replacingOccurrences(of: "https://x.example/\\", with: "").replacingOccurrences(of: ".webp", with: "")
    XCTAssertEqual(js.evaluateScript("new RegExp(dewRegex, 'i').exec('https://pics.example/a/img/cat.png')[\(n)]")?.toString(), "cat",
                   "\(pathRegex) → \(pathSub)")
    // The same through a split: each piece's substitution names its own regex's group.
    let pieces = one(js, #"{"id":6,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/\\1.webp"}},"condition":{"regexFilter":"\\/img\\/([a-z]+)\\.png","requestDomains":["pics.example","art.example"]}}"#)["rules"] as? [[String: Any]] ?? []
    XCTAssertEqual(pieces.count, 2)
    for (piece, site) in zip(pieces, ["pics.example", "art.example"]) {
      let regex = (piece["condition"] as? [String: Any])?["regexFilter"] as? String ?? ""
      let sub = ((piece["action"] as? [String: Any])?["redirect"] as? [String: Any])?["regexSubstitution"] as? String ?? ""
      js.setObject(regex, forKeyedSubscript: "dewRegex" as NSString)
      let k = sub.replacingOccurrences(of: "https://x.example/\\", with: "").replacingOccurrences(of: ".webp", with: "")
      XCTAssertEqual(js.evaluateScript("new RegExp(dewRegex, 'i').exec('https://\(site)/img/dog.png')[\(k)]")?.toString(), "dog", "\(regex) → \(sub)")
    }
  }

  func testARegexWebKitRefusesIsNeverWritten() {
    let js = context()
    let rule = #"{"id":1,"action":{"type":"block"},"condition":{"regexFilter":"[a-z]+://[^/?]*\\/collect","requestDomains":["track.example"]}}"#
    let folded = one(js, rule)
    let regex = try? XCTUnwrap(((folded["rule"] as? [String: Any])?["condition"] as? [String: Any])?["regexFilter"] as? String)
    XCTAssertEqual(folded["kind"] as? String, "folded")
    // WebKit's check refusing that fold: the rule goes the next way (here, left out), never with the refused regex.
    let refused = one(js, rule, unsupported: [regex ?? ""])
    XCTAssertEqual(refused["kind"] as? String, "leftOut")
    let strict = #"{"id":2,"action":{"type":"redirect","redirect":{"regexSubstitution":"https://x.example/s.html#\\0"}},"condition":{"regexFilter":"^https?://.*","requestDomains":["bad.example"]}}"#
    let strictFold = ((one(js, strict)["rule"] as? [String: Any])?["condition"] as? [String: Any])?["regexFilter"] as? String ?? ""
    XCTAssertEqual(one(js, strict, unsupported: [strictFold])["kind"] as? String, "rewritten")
  }

  func testSplitsAndTheirCaps() throws {
    let js = context()
    func guarded(_ rules: String, perList: Int = WebKitRuleGuard.splitPerList) -> [String: Any] {
      js.setObject(rules, forKeyedSubscript: "dewRules" as NSString)
      let text = js.evaluateScript("JSON.stringify(dewRuleGuard.guard(JSON.parse(dewRules), 1, {}, { perRule: 50, perList: \(perList) }))")?.toString() ?? "{}"
      return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }
    let split = #"{"id":7,"action":{"type":"block"},"condition":{"regexFilter":"[a-z]+://[^/?]*\/collect","requestDomains":["track.example","t2.example","t3.example"]}}"#
    let other = #"{"id":8,"action":{"type":"block"},"condition":{"urlFilter":"||ads.example^"}}"#
    let out = guarded("[\(split),\(other)]")
    let rules = try XCTUnwrap(out["rules"] as? [[String: Any]])
    let pieces = rules.filter { ($0["id"] as? Int) != 8 }
    XCTAssertEqual(pieces.count, 3, "one rule per site")
    // Each piece matches its own site's address and no other site's.
    for (piece, site) in zip(pieces, ["track.example", "t2.example", "t3.example"]) {
      let regex = try XCTUnwrap((piece["condition"] as? [String: Any])?["regexFilter"] as? String)
      XCTAssertNil((piece["condition"] as? [String: Any])?["requestDomains"])
      XCTAssertTrue(matches(js, regex, "https://\(site)/collect"), regex)
      XCTAssertFalse(matches(js, regex, "https://shop.example/collect"), regex)
    }
    let ids = pieces.compactMap { $0["id"] as? Int }
    XCTAssertEqual(Set(ids).count, 3, "ids of their own")
    XCTAssertFalse(ids.contains(7) || ids.contains(8), "clear of the list's ids")
    XCTAssertTrue(ids.allSatisfy { $0 > 0 && $0 < 2_147_483_645 })
    // The relay sends only what changed, by id: the same rules split again keep their ids, whatever else changed.
    let again = guarded("[\(other.replacingOccurrences(of: "ads.example", with: "more-ads.example")),\(split)]")
    let againIds = (again["rules"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? Int }.filter { $0 != 8 }
    XCTAssertEqual(againIds, ids)
    // Over the list's cap: the rule that would pass it is left out, whole.
    let capped = guarded("[\(split),\(other)]", perList: 1)
    XCTAssertEqual((capped["rules"] as? [[String: Any]])?.compactMap { $0["id"] as? Int }, [8])
    XCTAssertEqual((capped["report"] as? [String: Any])?["overCap"] as? Int, 1)
    XCTAssertEqual((capped["report"] as? [String: Any])?["leftOutIds"] as? [Int], [7])
  }

  /// Each rewrite into WebKit's regex subset: what it writes, that it matches what the original did (Chromium's reading),
  /// and how a redirect's group numbers follow. nil: left as it is.
  func testLoweringIntoWebKitsSubset() {
    struct Row { let name, regex: String; var sub: String? = nil; let to: String?; var toSub: String? = nil; var yes: [String] = []; var no: [String] = [] }
    let rows = [
      Row(name: "{n,m}: n copies, then m-n optional ones", regex: #"^https?://[a-z]{3,5}\.net/$"#, to: #"^https?://[a-z][a-z][a-z][a-z]?[a-z]?\.net/$"#,
          yes: ["https://abc.net/", "https://abcde.net/"], no: ["https://ab.net/", "https://abcdef.net/"]),
      Row(name: "{n} and {n,}", regex: #"/x[0-9]{2}/y{2,}"#, to: #"/x[0-9][0-9]/yyy*"#, yes: ["https://a.example/x12/yy"], no: ["https://a.example/x1/yy", "https://a.example/x12/y"]),
      Row(name: #"\d and \w, inside a class too"#, regex: #"/a\d[\w-]+\.js"#, to: #"/a[0-9][A-Za-z0-9_-]+\.js"#,
          yes: ["https://a.example/a1b_c-d.js"], no: ["https://a.example/ax.js"]),
      Row(name: "(?:…): a group, inline when nothing is on it", regex: #"^https://(?:www\.)?ex\.example/(?:ads)/"#, to: #"^https://(www\.)?ex\.example/ads/"#,
          yes: ["https://ex.example/ads/1", "https://www.ex.example/ads/1"], no: ["https://wwwx.ex.example/ads/1"]),
      Row(name: "a|b of single characters: a class", regex: #"/(?:a|b|\.)x"#, to: #"/[ab.]x"#, yes: ["https://e.example/bx"], no: ["https://e.example/cx"]),
      Row(name: "a last group (x.*|y.*|$): ([xy].*)?$", regex: #"/ga\.js(?:\?.*|#.*|$)"#, to: #"/ga\.js([?#].*)?$"#,
          yes: ["https://e.example/ga.js", "https://e.example/ga.js?v=1", "https://e.example/ga.js#x"], no: ["https://e.example/ga.jsx", "https://e.example/ga.js/x"]),
      Row(name: "(:|/|$) as a last group", regex: #"^http://[^.]+\.[^.]+(:|/|$)"#, to: #"^http://[^.]+\.[^.]+([:/].*)?$"#,
          yes: ["http://a.example/x", "http://a.example:80", "http://a.example"], no: ["http://a.example.b"]),
      Row(name: "(?:…) before a copied group: its number moves up", regex: #"^https://(?:www\.)?e\.example/\?u=(\d+)"#, sub: #"https://x.example/\1"#,
          to: #"^https://(www\.)?e\.example/\?u=([0-9]+)"#, toSub: #"https://x.example/\2"#),
      Row(name: "a copied group pushed past 9: left as it is", regex: #"(?:a)?(b)(c)(d)(e)(f)(g)(h)(i)(j)\d"#, sub: #"\9"#, to: nil),
      Row(name: "a lazy quantifier with a copied group: left as it is", regex: #"/(\w+?)/x"#, sub: #"\1"#, to: nil),
      Row(name: "a reshaped last group a redirect copies: left as it is", regex: #"/a(\?.*|$)"#, sub: #"x\1"#, to: nil),
      Row(name: "other a|b: left as it is", regex: #"/(?:ab|cd)/"#, to: nil),
      Row(name: #"\b: left as it is"#, regex: #"/ads\b"#, to: nil),
      Row(name: "a repeated capturing group: left as it is", regex: #"/(ab){2}"#, to: nil),
      Row(name: "nothing to lower: left as it is", regex: #"^https://e\.example/[a-z]+"#, to: nil),
    ]
    let js = context()
    for row in rows {
      js.setObject(row.regex, forKeyedSubscript: "dewRegex" as NSString)
      js.setObject(row.sub ?? NSNull(), forKeyedSubscript: "dewSub" as NSString)
      let text = js.evaluateScript("JSON.stringify(dewRuleGuard.lower(dewRegex, dewSub))")?.toString() ?? "null"
      let out = (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) as? [String: Any]
      XCTAssertEqual(out?["regex"] as? String, row.to, row.name)
      if let toSub = row.toSub { XCTAssertEqual(out?["substitution"] as? String, toSub, row.name) }
      for url in row.yes {
        XCTAssertTrue(matches(js, row.regex, url), "\(row.name): the original matches \(url)")
        XCTAssertTrue(matches(js, row.to ?? row.regex, url), "\(row.name): lowered, still \(url)")
      }
      for url in row.no {
        XCTAssertFalse(matches(js, row.regex, url), "\(row.name): the original doesn't match \(url)")
        XCTAssertFalse(matches(js, row.to ?? row.regex, url), "\(row.name): lowered, still not \(url)")
      }
    }
    // The copied group is the same part of the address after lowering.
    js.setObject(#"^https://(www\.)?e\.example/\?u=([0-9]+)"#, forKeyedSubscript: "dewRegex" as NSString)
    XCTAssertEqual(js.evaluateScript("new RegExp(dewRegex, 'i').exec('https://www.e.example/?u=42')[2]")?.toString(), "42")
  }

  func testRuleFiles() throws {
    // A file with no such rule is left as it is, unparsed.
    XCTAssertNil(WebKitRuleGuard.guarded(Data(#"[{"id":1,"action":{"type":"block"},"condition":{"urlFilter":"||a.example^"}}]"#.utf8)))
    let file = #"""
      [{"id":1,"action":{"type":"block"},"condition":{"urlFilter":"||a.example^"}},
       {"id":2,"action":{"type":"block"},"condition":{"regexFilter":"^https?://.*","requestDomains":["bad.example"]}},
       {"id":3,"action":{"type":"block"},"condition":{"regexFilter":"[a-z]+://[^/?]*\\/collect","requestDomains":\#(domains(150))}},
       {"id":4,"action":{"type":"block"},"condition":{"regexFilter":"^https://[a-z]{2}\\.example/"}}]
      """#
    let outcome = try XCTUnwrap(WebKitRuleGuard.guarded(Data(file.utf8)))
    XCTAssertEqual([outcome.lowered, outcome.rewritten, outcome.folded, outcome.kept, outcome.leftOut], [1, 0, 1, 0, 1])
    let rules = try XCTUnwrap(try JSONSerialization.jsonObject(with: outcome.data) as? [[String: Any]])
    XCTAssertEqual(rules.compactMap { $0["id"] as? Int }, [1, 2, 4], "the left-out rule gone, the others in order")
    let lowered = #"^https://[a-z][a-z]\.example/"#
    XCTAssertEqual((rules.last?["condition"] as? [String: Any])?["regexFilter"] as? String, lowered)
    XCTAssertTrue(outcome.regexes.contains(lowered), "a lowered regex goes to WebKit's check")
    // One WebKit's check refused is left as it was.
    let again = try XCTUnwrap(WebKitRuleGuard.guarded(Data(file.utf8), unsupported: [lowered]))
    XCTAssertEqual(again.lowered, 0)
    // A file whose only regex needs nothing is left as it is: `(?:…)` alone too, as WebKit takes it.
    XCTAssertNil(WebKitRuleGuard.guarded(Data(#"[{"id":1,"action":{"type":"block"},"condition":{"regexFilter":"^https://(?:www\\.)?a\\.example/"}}]"#.utf8)))
  }
}
