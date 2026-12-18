@testable import DewCore
import XCTest

/// Which rules Dew applies itself as a site pause on WebKit pages (`WebKitSitePauses`): a rule it holds never reaches
/// WebKit, so one held that isn't a whole-site pause in Chrome would let a site's requests through that Chrome blocks.
final class WebKitSitePausesTests: XCTestCase {
  private func rule(_ condition: [String: Any], type: String = "allowAllRequests", priority: Int = 2) -> [String: Any] {
    ["id": 2, "priority": priority, "action": ["type": type], "condition": condition]
  }

  func testWhichRulesAreASitePause() {
    struct Row {
      let name: String
      let condition: [String: Any]
      var type = "allowAllRequests"
      /// The sites and whether it covers frames elsewhere; nil: not a site pause.
      let pause: (sites: [String], frames: Bool)?
    }
    let rows: [Row] = [
      Row(name: "uBO Lite's: sites by requestDomains, pages only",
          condition: ["requestDomains": ["Example.com", "news.example.org"], "resourceTypes": ["main_frame"]], pause: (["example.com", "news.example.org"], false)),
      Row(name: "AdBlock's: a ||site^ filter, pages and frames",
          condition: ["urlFilter": "||example.com^", "resourceTypes": ["main_frame", "sub_frame"]], pause: (["example.com"], true)),
      Row(name: "localhost", condition: ["requestDomains": ["localhost"], "resourceTypes": ["main_frame"]], pause: (["localhost"], false)),
      Row(name: "case sensitivity named", condition: ["urlFilter": "||example.com^", "isUrlFilterCaseSensitive": false, "resourceTypes": ["main_frame"]],
          pause: (["example.com"], false)),
      // Look-alikes: allow rules a whole-site switch would widen.
      Row(name: "a path after the site", condition: ["urlFilter": "||example.com/shop^", "resourceTypes": ["main_frame"]], pause: nil),
      Row(name: "no separator after the site", condition: ["urlFilter": "||example.com", "resourceTypes": ["main_frame"]], pause: nil),
      Row(name: "a wildcard", condition: ["urlFilter": "||*.example.com^", "resourceTypes": ["main_frame"]], pause: nil),
      Row(name: "a port", condition: ["urlFilter": "||example.com:8080^", "resourceTypes": ["main_frame"]], pause: nil),
      Row(name: "only from some sites", condition: ["requestDomains": ["example.com"], "initiatorDomains": ["other.example"], "resourceTypes": ["main_frame"]], pause: nil),
      Row(name: "one tab", condition: ["requestDomains": ["example.com"], "tabIds": [3], "resourceTypes": ["main_frame"]], pause: nil),
      Row(name: "everywhere except (uBO Lite's other mode)", condition: ["excludedRequestDomains": ["example.com"], "resourceTypes": ["main_frame"]], pause: nil),
      Row(name: "some methods", condition: ["requestDomains": ["example.com"], "requestMethods": ["get"], "resourceTypes": ["main_frame"]], pause: nil),
      Row(name: "frames only", condition: ["requestDomains": ["example.com"], "resourceTypes": ["sub_frame"]], pause: nil),
      Row(name: "no resource types", condition: ["requestDomains": ["example.com"]], pause: nil),
      Row(name: "scripts too", condition: ["requestDomains": ["example.com"], "resourceTypes": ["main_frame", "script"]], pause: nil),
      Row(name: "no sites", condition: ["requestDomains": [String](), "resourceTypes": ["main_frame"]], pause: nil),
      Row(name: "a one-label name", condition: ["requestDomains": ["intranet"], "resourceTypes": ["main_frame"]], pause: nil),
      Row(name: "both a filter and domains", condition: ["requestDomains": ["example.com"], "urlFilter": "||example.com^", "resourceTypes": ["main_frame"]], pause: nil),
      Row(name: "an allow, not allowAllRequests", condition: ["requestDomains": ["example.com"], "resourceTypes": ["main_frame"]], type: "allow", pause: nil),
    ]
    for row in rows {
      let pause = WebKitSitePauses.sitePause(rule(row.condition, type: row.type))
      XCTAssertEqual(pause?.sites, row.pause?.sites, row.name)
      XCTAssertEqual(pause?.frames, row.pause?.frames, row.name)
    }
  }

  func testHeldOnlyWhenNoOtherRuleOutranksIt() {
    let pause = rule(["requestDomains": ["example.com"], "resourceTypes": ["main_frame"]], priority: 100)
    let frames = rule(["urlFilter": "||example.org^", "resourceTypes": ["main_frame", "sub_frame"]], priority: 100)
    let block = { (priority: Int) in self.rule(["urlFilter": "ads"], type: "block", priority: priority) }
    struct Row {
      let name: String
      let dynamic: [[String: Any]]
      var session: [[String: Any]] = []
      var staticTop = 0
      let held: [String]
    }
    let rows: [Row] = [
      Row(name: "above every block", dynamic: [block(99), pause], held: ["example.com"]),
      Row(name: "a tie (an allow wins it)", dynamic: [block(100), pause], held: ["example.com"]),
      Row(name: "a dynamic block above it", dynamic: [block(101), pause], held: []),
      Row(name: "a session block above it", dynamic: [pause], session: [block(101)], held: []),
      Row(name: "a static block above it", dynamic: [pause], staticTop: 500, held: []),
      Row(name: "a higher allow doesn't count", dynamic: [pause, rule(["urlFilter": "x"], type: "allow", priority: 900)], held: ["example.com"]),
      Row(name: "a pause of frames too goes to WebKit", dynamic: [frames, block(1)], held: []),
      Row(name: "a pause in the session rules", dynamic: [block(1)], session: [pause], held: ["example.com"]),
    ]
    for row in rows {
      let result = WebKitSitePauses.hold(dynamic: row.dynamic, session: row.session, staticTop: row.staticTop)
      XCTAssertEqual(result.sites, row.held, row.name)
      // What's held is out of what WebKit gets; everything else stays.
      let left = result.dynamic.count + result.session.count
      XCTAssertEqual(left, row.dynamic.count + row.session.count - (row.held.isEmpty ? 0 : 1), row.name)
    }
  }

  /// A held pause goes into a compile of its kind that runs anyway (WebKit would otherwise put the list back without it
  /// as that compile lands), stays in while only held pauses change, and its resume is one compile of what's left.
  func testHeldPausesGoIntoACompileThatRunsAnyway() {
    func pause(_ id: Int, _ site: String) -> [String: Any] {
      ["id": id, "priority": 2, "action": ["type": "allowAllRequests"], "condition": ["requestDomains": [site], "resourceTypes": ["main_frame"]]]
    }
    func block(_ id: Int) -> [String: Any] { ["id": id, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "ads\(id)"]] }
    let key = WebKitSitePauses.key
    struct Row {
      let name: String
      let dynamic: [[String: Any]]
      var session: [[String: Any]] = []
      /// What WebKit has of each kind (the rules last sent), and the held pauses compiled into it.
      let webkit: [String: [[String: Any]]]
      var compiledIn: [String: Set<String>] = [:]
      /// Whether WebKit applied a state of the extension since it loaded.
      var applied = true
      /// What goes to WebKit, by rule id, and the pauses compiled in after it.
      let sent: (dynamic: [Int], session: [Int])
      let compiledAfter: [String: [Int]]
      let held: [String]
    }
    let a = pause(10, "a.example"), b = pause(11, "b.example")
    let rows: [Row] = [
      Row(name: "only a pause changes: held, no compile", dynamic: [block(1), a], webkit: ["dynamic": [block(1)]],
          sent: ([1], []), compiledAfter: [:], held: ["a.example"]),
      Row(name: "another rule changes with it: the pause goes into that compile", dynamic: [block(1), block(2), a], webkit: ["dynamic": [block(1)]],
          sent: ([1, 2, 10], []), compiledAfter: ["dynamic": [10]], held: ["a.example"]),
      Row(name: "one compiled in, another pause alone: the first stays in, the second is held", dynamic: [block(1), a, b],
          webkit: ["dynamic": [block(1), a]], compiledIn: ["dynamic": [key(a)]],
          sent: ([1, 10], []), compiledAfter: ["dynamic": [10]], held: ["a.example", "b.example"]),
      Row(name: "the one compiled in resumed: one compile, the held one goes in with it", dynamic: [block(1), b],
          webkit: ["dynamic": [block(1), a]], compiledIn: ["dynamic": [key(a)]],
          sent: ([1, 11], []), compiledAfter: ["dynamic": [11]], held: ["b.example"]),
      Row(name: "a never compiled in resumed: nothing changes, no compile", dynamic: [block(1)], webkit: ["dynamic": [block(1)]],
          sent: ([1], []), compiledAfter: [:], held: []),
      Row(name: "a session pause stays held while only the dynamic rules compile", dynamic: [block(1), block(2)], session: [a],
          webkit: ["dynamic": [block(1)], "session": []], sent: ([1, 2], []), compiledAfter: [:], held: ["a.example"]),
      Row(name: "nothing applied yet since its load: the compile that runs anyway leaves the pause held", dynamic: [block(1), block(2), a],
          webkit: ["dynamic": [block(1)]], applied: false, sent: ([1, 2], []), compiledAfter: [:], held: ["a.example"]),
      Row(name: "nothing applied yet: one compiled in before its load stays in", dynamic: [block(1), block(2), a, b],
          webkit: ["dynamic": [block(1), a]], compiledIn: ["dynamic": [key(a)]], applied: false,
          sent: ([1, 2, 10], []), compiledAfter: ["dynamic": [10]], held: ["a.example", "b.example"]),
      Row(name: "each kind's pauses go into that kind's compile", dynamic: [block(1), b], session: [block(3), a],
          webkit: ["dynamic": [block(1)], "session": []], sent: ([1], [3, 10]), compiledAfter: ["session": [10]], held: ["a.example", "b.example"]),
    ]
    for row in rows {
      let has = row.webkit.mapValues { Set($0.map(key)) }
      let result = WebKitSitePauses.hold(dynamic: row.dynamic, session: row.session, staticTop: 0, foldsIn: row.applied, compiledIn: row.compiledIn) { kind, rules in
        Set(rules.map(key)) != (has[kind] ?? [])
      }
      let ids = { (rules: [[String: Any]]) in rules.compactMap { ($0["id"] as? NSNumber)?.intValue } }
      XCTAssertEqual(ids(result.dynamic), row.sent.dynamic, row.name)
      XCTAssertEqual(ids(result.session), row.sent.session, row.name)
      XCTAssertEqual(result.compiledIn, row.compiledAfter.mapValues { Set($0.map { id in key(id == 10 ? a : b) }) }, row.name)
      XCTAssertEqual(result.sites, row.held, row.name)
    }
  }

  func testAnAllowAllRequestsForPagesAndFramesGoesToWebKitAsTwoRules() {
    func rule(_ id: Int, _ type: String, _ types: [String]?) -> [String: Any] {
      var condition: [String: Any] = ["requestDomains": ["example.com"]]
      if let types { condition["resourceTypes"] = types }
      return ["id": id, "priority": 2010, "action": ["type": type], "condition": condition]
    }
    let top = Int(Int32.max)
    let rows: [(String, [[String: Any]], [(Int, [String]?)])] = [
      ("pages and frames: two", [rule(7, "allowAllRequests", ["main_frame", "sub_frame"])], [(7, ["main_frame"]), (top, ["sub_frame"])]),
      ("pages alone: as is", [rule(7, "allowAllRequests", ["main_frame"])], [(7, ["main_frame"])]),
      ("frames alone: as is", [rule(7, "allowAllRequests", ["sub_frame"])], [(7, ["sub_frame"])]),
      ("an allow, not allowAllRequests: as is", [rule(7, "allow", ["main_frame", "sub_frame"])], [(7, ["main_frame", "sub_frame"])]),
      ("the top id taken: the next down", [rule(top, "block", nil), rule(7, "allowAllRequests", ["main_frame", "sub_frame"])],
       [(top, nil), (7, ["main_frame"]), (top - 1, ["sub_frame"])]),
      ("two: two twins", [rule(7, "allowAllRequests", ["main_frame", "sub_frame"]), rule(8, "allowAllRequests", ["sub_frame", "main_frame"])],
       [(7, ["main_frame"]), (top, ["sub_frame"]), (8, ["main_frame"]), (top - 1, ["sub_frame"])]),
    ]
    for (name, rules, expected) in rows {
      let split = WebKitSitePauses.splitFrameAllows(rules)
      XCTAssertEqual(split.map { ($0["id"] as? NSNumber)?.intValue ?? -1 }, expected.map(\.0), name)
      XCTAssertEqual(split.map { ($0["condition"] as? [String: Any])?["resourceTypes"] as? [String] }, expected.map(\.1), name)
      XCTAssertEqual(split.map { $0["priority"] as? Int }, Array(repeating: 2010, count: expected.count), name)
    }
    // The same rules, the same split (a state's hash stays put).
    let rules = [rule(3, "allowAllRequests", ["main_frame", "sub_frame"])]
    XCTAssertEqual(WebKitSitePauses.splitFrameAllows(rules).map { ($0["id"] as? NSNumber)?.intValue }, WebKitSitePauses.splitFrameAllows(rules).map { ($0["id"] as? NSNumber)?.intValue })
  }
}
