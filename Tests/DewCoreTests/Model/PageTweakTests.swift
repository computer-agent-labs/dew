import XCTest
@testable import DewCore

/// Page tweaks: the step vocabulary, its checks, the plan the page script reads.
@MainActor
final class PageTweakTests: XCTestCase {
  private func step(_ verb: String, _ args: LiveValue) -> LiveValue { .object([verb: args]) }
  private func target(_ fields: [String: String]) -> LiveValue { .object(fields.mapValues(LiveValue.string)) }

  func testTheVocabulary() {
    XCTAssertEqual(PageTweakStep(step("hide", target(["role": "Region", "name": " Shorts ", "fallback": "ytd-reel-shelf-renderer"]))),
                   .hide(PageTweakTarget(role: "region", name: "Shorts", selector: "ytd-reel-shelf-renderer")))
    XCTAssertEqual(PageTweakStep(step("hide", target(["selector": "#promo > .ad"]))), .hide(PageTweakTarget(selector: "#promo > .ad")))
    XCTAssertEqual(PageTweakStep(step("style", .object(["selector": .string("#text"), "set": .object(["color": .string("#333"),
                                                                                                   "max-width": .string("60ch")])]))),
                   .style(PageTweakTarget(selector: "#text"), ["color": "#333", "max-width": "60ch"]))
    XCTAssertEqual(PageTweakStep(step("zoom", .number(1.25))), .zoom(1.25))
    XCTAssertEqual(PageTweakStep(step("zoom", .object(["level": .number(2)]))), .zoom(2))
    XCTAssertEqual(PageTweakStep(step("dark", .bool(true))), .dark)
    XCTAssertEqual(PageTweakStep(step("font", .string("Georgia"))), .font("Georgia"))
    XCTAssertEqual(PageTweakStep(step("font", .object(["family": .string("monospace")]))), .font("monospace"))
  }

  func testWhatAPageStepCantBe() {
    func refused(_ v: LiveValue, _ why: String, file: StaticString = #filePath, line: UInt = #line) {
      if case .ok = PageTweakCheck.parse(v) { XCTFail("kept: \(why)", file: file, line: line) }
    }
    refused(step("js", .string("alert(1)")), "no script step")
    refused(step("click", target(["selector": "button"])), "not in a2's vocabulary")
    refused(step("hide", target(["role": "link"])), "a role without a name would hide every link")
    refused(step("hide", target(["name": "Shorts"])), "a name without a role")
    refused(step("hide", target(["selector": "a{} body"])), "braces")
    refused(step("hide", target(["selector": "@import url(x)"])), "an at-rule")
    refused(step("hide", target(["selector": "a /* x */"])), "a comment")
    refused(step("hide", target(["selector": "<script>"])), "markup")
    refused(step("hide", target(["selector": String(repeating: "a", count: 301)])), "too long")
    refused(step("hide", target(["selector": "div:has(> .ad)"])), ":has( can make every change re-check the page")
    refused(step("style", .object(["selector": .string("p"), "set": .object(["background-image": .string("none")])])), "a property off the list")
    refused(step("style", .object(["selector": .string("p"), "set": .object(["background-color": .string("url(https://x.example/a)")])])),
            "a value that loads")
    refused(step("style", .object(["selector": .string("p"), "set": .object(["color": .string("red; position: fixed")])])), "a second declaration")
    refused(step("style", .object(["selector": .string("p"), "set": .object(["color": .string("image-set(x)")])])), "a function off the list")
    refused(step("style", .object(["selector": .string("p"), "set": .object(["display": .string("table")])])), "a display value off the list")
    refused(step("style", .object(["selector": .string("p"), "set": .object([:])])), "nothing set")
    refused(step("zoom", .number(5)), "past 300%")
    refused(step("font", .string("Comic Sans; color: red")), "more than a name")
    // Allowed functions.
    XCTAssertNotNil(PageTweakStep(step("style", .object(["selector": .string("p"), "set": .object(["color": .string("rgba(0, 0, 0, 0.5)"),
                                                                                                    "width": .string("calc(100% - 20px)")])]))))
  }

  func testAPageTweakIsCheckedStepByStep() {
    let site = TweakWhere(site: "example.com")
    let ok = TweakRecipe(name: "Quiet", kind: .page, scope: site, steps: [step("dark", .null), step("hide", target(["selector": ".ad"]))])
    XCTAssertEqual(TweakCheck.check(ok).problems, [])
    let bad = TweakRecipe(name: "Quiet", kind: .page, scope: site, steps: [step("dark", .null), step("js", .string("x"))])
    XCTAssertEqual(TweakCheck.check(bad).problems, [.pageStep(1, "“js” isn't a page step")])
    // Commands and rules aren't page steps: their own pieces check them.
    XCTAssertEqual(TweakCheck.check(TweakRecipe(name: "Morning", kind: .command, steps: [step("open", .string("https://a.example"))])).problems, [])
  }

  func testThePlanIsDataForEverySitesActiveTweaks() throws {
    let library = BrowserLibrary()
    let a = try library.addTweak(TweakRecipe(name: "No Shorts", kind: .page, scope: TweakWhere(site: "youtube.com"),
                                             steps: [step("hide", target(["role": "region", "name": "Shorts"]))])).get()
    let b = try library.addTweak(TweakRecipe(name: "Dark docs", kind: .page, scope: TweakWhere(site: "docs.example.com"),
                                             steps: [step("dark", .null)])).get()
    _ = try library.addTweak(TweakRecipe(name: "Morning", kind: .command, steps: [step("open", .string("https://mail.example"))])).get()
    library.setTweak(b.id, on: false)
    let plan = PageTweakPlan.plan(library.activeTweaks)
    XCTAssertEqual(plan.count, 1, "only active page tweaks")
    XCTAssertEqual(plan[0]["id"] as? String, a.id.uuidString)
    XCTAssertEqual(plan[0]["site"] as? String, "youtube.com")
    let json = PageTweakPlan.json(plan)
    XCTAssertTrue(json.contains(#""op":"hide""#), json)
    // A name with quotes stays data in the script: JSON, never pasted into code.
    let quoted = try library.addTweak(TweakRecipe(name: "Q", kind: .page, scope: TweakWhere(site: "x.example"),
                                                  steps: [step("hide", target(["role": "region", "name": "a\"); alert(1); (\""]))])).get()
    let script = PageTweakScript.apply(PageTweakPlan.json(PageTweakPlan.plan([quoted])))
    XCTAssertTrue(script.contains(#"a\"); alert(1); (\""#), "escaped inside a JSON string")
  }

  func testWhichPagesATweakIsFor() throws {
    let t = Tweak(recipe: TweakCheck.check(TweakRecipe(name: "A", kind: .page, scope: TweakWhere(site: "youtube.com"),
                                                       steps: [step("dark", .null)])).recipe)
    XCTAssertTrue(PageTweakPlan.applies(t, toHost: "youtube.com"))
    XCTAssertTrue(PageTweakPlan.applies(t, toHost: "www.youtube.com"))
    XCTAssertTrue(PageTweakPlan.applies(t, toHost: "m.youtube.com"))
    XCTAssertFalse(PageTweakPlan.applies(t, toHost: "notyoutube.com"))
    XCTAssertFalse(PageTweakPlan.applies(t, toHost: "youtube.com.evil.example"))
    XCTAssertFalse(PageTweakPlan.applies(t, toHost: nil))
    let library = BrowserLibrary()
    _ = try library.addTweak(t.recipe).get()
    XCTAssertEqual(library.pageTweaks(forHost: "www.youtube.com").count, 1)
    XCTAssertEqual(library.pageTweaks(forHost: "example.com").count, 0)
  }

  func testOnePersonsSiteOnAPlatformIsItsOwnSite() throws {
    XCTAssertEqual(TweakCheck.site("alice.substack.com"), "alice.substack.com")
    XCTAssertEqual(TweakCheck.site("https://news.alice.substack.com/p/1"), "alice.substack.com")
    XCTAssertEqual(TweakCheck.site("substack.com"), "substack.com", "the platform's own site")
    XCTAssertEqual(TweakCheck.site("shop.myshopify.com"), "shop.myshopify.com")
    let t = Tweak(recipe: TweakCheck.check(TweakRecipe(name: "A", kind: .page, scope: TweakWhere(site: "alice.substack.com"),
                                                       steps: [step("dark", .null)])).recipe)
    XCTAssertTrue(PageTweakPlan.applies(t, toHost: "alice.substack.com"))
    XCTAssertFalse(PageTweakPlan.applies(t, toHost: "bob.substack.com"))
    XCTAssertFalse(PageTweakPlan.applies(t, toHost: "substack.com"))
  }

  func testASyncedTweakThatDoesntPassSaysWhy() {
    var t = Tweak(recipe: TweakRecipe(name: "Click", kind: .page, scope: TweakWhere(site: "example.com"), steps: [step("click-once", .null)]))
    XCTAssertEqual(TweaksSettingsText.subtitle(t, workspaceTitle: nil, problems: TweakCheck.check(t.recipe).problems),
                   "Page · Needs a newer Dew · example.com", "a step a newer Dew added")
    t.recipe.steps = [step("dark", .null)]
    t.recipe.name = "Two\nlines"
    XCTAssertEqual(TweaksSettingsText.subtitle(t, workspaceTitle: nil, problems: TweakCheck.check(t.recipe).problems),
                   "Page · Can't run here · example.com")
    t.recipe.kind = "window"
    XCTAssertEqual(TweaksSettingsText.subtitle(t, workspaceTitle: nil, problems: TweakCheck.check(t.recipe).problems),
                   "Needs a newer Dew · example.com", "the kind says it already")
  }

  func testHideThisMakesATweakFromWhatWasPointedAt() throws {
    let named = try XCTUnwrap(PageTweakFromPick.recipe(role: "region", name: "  Shorts\n ", selector: "#shorts", tag: "section", site: "youtube.com"))
    XCTAssertEqual(named.name, "Hide Shorts")
    XCTAssertEqual(named.scope.site, "youtube.com")
    XCTAssertEqual(named.steps.first.flatMap(PageTweakStep.init), .hide(PageTweakTarget(role: "region", name: "Shorts", selector: "#shorts")))
    XCTAssertEqual(TweakCheck.check(named).problems, [])
    // A positional selector names a place in this page's layout: dropped; found by its name alone.
    let placed = try XCTUnwrap(PageTweakFromPick.recipe(role: "region", name: "Shorts", selector: "#content > div:nth-of-type(2)",
                                                        tag: "div", site: "youtube.com"))
    XCTAssertEqual(placed.steps.first.flatMap(PageTweakStep.init), .hide(PageTweakTarget(role: "region", name: "Shorts")))
    // No name, an anchored selector: that alone.
    let anchored = try XCTUnwrap(PageTweakFromPick.recipe(role: "", name: "", selector: "#promo", tag: "div", site: "example.com"))
    XCTAssertEqual(anchored.name, "Hide div")
    XCTAssertEqual(anchored.steps.first.flatMap(PageTweakStep.init), .hide(PageTweakTarget(selector: "#promo", count: 1)))
    // An anchored selector without a name keeps how many it found here: on another page that finds more, it hides none.
    let card = try XCTUnwrap(PageTweakFromPick.recipe(role: "", name: "", selector: "main > div[data-testid=\"card\"]", tag: "div",
                                                      site: "example.com", matches: 1))
    XCTAssertEqual(card.steps.first.flatMap(PageTweakStep.init),
                   .hide(PageTweakTarget(selector: "main > div[data-testid=\"card\"]", count: 1)))
    XCTAssertEqual(named.steps.first.flatMap(PageTweakStep.init)?.target?.count, nil, "a named target has no count: its name finds it")
    XCTAssertNil(PageTweakStep(step("hide", .object(["selector": .string(".x"), "count": .number(0)]))), "a count is 1 to 100")
    // No name and only a place: refused, rather than hide something else on another page.
    XCTAssertNil(PageTweakFromPick.recipe(role: "", name: "", selector: "body > div:nth-of-type(3)", tag: "div", site: "example.com"))
    // A path from the root, or anchored only on an ancestor, is a place too: dropped, the name alone kept.
    for path in ["body > main > section > div", "#contents > div > div", "main section", "html > body > div.x"] {
      let r = try XCTUnwrap(PageTweakFromPick.recipe(role: "region", name: "Deals", selector: path, tag: "section", site: "example.com"), path)
      XCTAssertEqual(r.steps.first.flatMap(PageTweakStep.init), .hide(PageTweakTarget(role: "region", name: "Deals")), path)
      XCTAssertNil(PageTweakFromPick.recipe(role: "", name: "", selector: path, tag: "div", site: "example.com"), path)
    }
  }

  /// The press script on real pages: what it clicks, and when it clicks nothing.
  func testAPressFindsTheOneThingItNames() async throws {
    let next = PageTweakTarget(role: "button", name: "Next")
    let hit = #"onclick="document.body.dataset.hits = Number(document.body.dataset.hits || 0) + 1""#
    let cases: [(String, PageTweakTarget, String, found: Int, hits: Int)] = [
      ("its name", next, "<button \(hit)>Next</button><button>Next season</button>", 1, 1),
      ("the start of its name", PageTweakTarget(role: "link", name: "Next Episode"),
       ##"<a href="#a" \##(hit)>Next Episode: The Storm</a><a href="#b">Next Episodes</a>"##, 1, 1),
      ("a player's, hidden while the pointer rests", next, #"<div style="visibility: hidden"><button aria-label="Next" \#(hit)>x</button></div>"#, 1, 1),
      ("the one on screen", next, #"<button style="display: none">Next</button><button \#(hit)>Next</button>"#, 1, 1),
      ("one link drawn twice", PageTweakTarget(role: "link", name: "Next"), ##"<a href="#n" \##(hit)>Next</a><a href="#n" \##(hit)>Next</a>"##, 1, 1),
      ("its selector", PageTweakTarget(role: "button", name: "Gone", selector: "[data-t=next]"), "<div data-t=next \(hit)>go</div>", 1, 1),
      ("its longer name before its selector", PageTweakTarget(role: "button", name: "Next episode", selector: "#delete"),
       "<button \(hit)>Next episode: The Storm</button><button id=delete onclick='document.body.dataset.hits = 9'>Delete</button>", 1, 1),
      ("two of them", next, "<button \(hit)>Next</button><button \(hit)>Next</button>", 2, 0),
      ("off", next, "<button disabled \(hit)>Next</button>", 0, 0),
      ("nothing", next, "<p>Next</p>", 0, 0),
    ]
    let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
    try await DOMTestWebViewPool.shared.withView(frame: frame) { view in
      for (what, target, html, found, hits) in cases {
        try await view.load(html: "<body>\(html)</body>", baseURL: URL(string: "https://example.com/")!, frame: frame, sources: []) { _ in }
        let looked = try await view.evalJS(PageTweakScript.press(target, click: false)) as? [String: Any]
        XCTAssertEqual(looked?["found"] as? Int, found, "\(what): looking")
        _ = try await view.evalJS(PageTweakScript.press(target, click: true, host: "another.example"))
        _ = try await view.evalJS(PageTweakScript.press(target, click: true, host: "example.com"))
        let clicks = try await view.evalJS("Number(document.body.dataset.hits || 0)") as? Int
        XCTAssertEqual(clicks, hits, "\(what): clicks")
      }
    }
  }

  func testWhatCountsAsAnchored() {
    for s in ["#promo", "section#news", "[data-testid=\"shelf\"]", "div[aria-label=\"Ads\"]", "#feed > div[data-ad]"] {
      XCTAssertTrue(PageTweakCheck.isAnchored(s), s)
    }
    for s in ["body", "html", "body > main", "#contents > div > div", ".ad", "div.banner", "#a > div:nth-of-type(2)", "div:has(#x)"] {
      XCTAssertFalse(PageTweakCheck.isAnchored(s), s)
    }
  }

  func testASwitchTurnedOnEndsAPauseHere() throws {
    let library = BrowserLibrary()
    let t = try library.addTweak(TweakRecipe(name: "A", kind: .page, scope: TweakWhere(site: "example.com"), steps: [step("dark", .null)])).get()
    _ = library.changeLog.drain()
    library.tweaksPausedHere.insert(t.id)
    XCTAssertFalse(library.tweakShowsOn(t), "a paused tweak's switch shows off")
    XCTAssertTrue(library.activeTweaks.isEmpty)
    library.setTweak(t.id, on: true)
    XCTAssertTrue(library.tweaksPausedHere.isEmpty, "turning it on ends the pause")
    XCTAssertEqual(library.changeLog.drain().tweaks, [], "and writes nothing synced: it was on")
    XCTAssertEqual(library.activeTweaks.map(\.id), [t.id])
  }

  func testEachPageGetsItsOwnPlan() throws {
    let library = BrowserLibrary()
    let work = Fixture.workspace("Work", in: library).id, home = Fixture.workspace("Home", in: library).id
    let yt = try library.addTweak(TweakRecipe(name: "No Shorts", kind: .page, scope: TweakWhere(site: "youtube.com"),
                                              steps: [step("dark", .null)])).get()
    let workOnly = try library.addTweak(TweakRecipe(name: "Quiet at work", kind: .page, scope: TweakWhere(site: "youtube.com", workspaceID: work),
                                                    steps: [step("zoom", .number(0.9))])).get()
    _ = try library.addTweak(TweakRecipe(name: "Other", kind: .page, scope: TweakWhere(site: "example.com"), steps: [step("dark", .null)])).get()
    func ids(_ plan: [[String: Any]]) -> Set<String> { Set(plan.compactMap { $0["id"] as? String }) }
    XCTAssertEqual(ids(PageTweakPlan.plan(library.activeTweaks, host: "www.youtube.com", workspaceID: home, isPrivate: false)),
                   [yt.id.uuidString], "only its site's, and not another workspace's")
    XCTAssertEqual(ids(PageTweakPlan.plan(library.activeTweaks, host: "m.youtube.com", workspaceID: work, isPrivate: false)),
                   [yt.id.uuidString, workOnly.id.uuidString])
    XCTAssertTrue(PageTweakPlan.plan(library.activeTweaks, host: "youtube.com", workspaceID: work, isPrivate: true).isEmpty,
                  "nothing on a private page")
    XCTAssertTrue(PageTweakPlan.plan(library.activeTweaks, host: "news.example.org", workspaceID: work, isPrivate: false).isEmpty)
  }

  func testAPlatformsOwnSiteIsItsOwnHostOnly() {
    let t = Tweak(recipe: TweakCheck.check(TweakRecipe(name: "A", kind: .page, scope: TweakWhere(site: "substack.com"),
                                                       steps: [step("dark", .null)])).recipe)
    XCTAssertTrue(PageTweakPlan.applies(t, toHost: "substack.com"))
    XCTAssertTrue(PageTweakPlan.applies(t, toHost: "www.substack.com"))
    XCTAssertFalse(PageTweakPlan.applies(t, toHost: "alice.substack.com"), "a person's own site there isn't the platform's")
    for site in ["medium.com", "wordpress.com"] {
      let p = Tweak(recipe: TweakCheck.check(TweakRecipe(name: "A", kind: .page, scope: TweakWhere(site: site), steps: [step("dark", .null)])).recipe)
      XCTAssertFalse(PageTweakPlan.applies(p, toHost: "someone." + site), site)
    }
    // The page script matches subdomains: the plan tells it this site is its own host only, so a page that went from
    // substack.com to alice.substack.com by a link doesn't keep substack.com's tweak.
    XCTAssertEqual(PageTweakPlan.plan([t]).first?["exact"] as? Bool, true)
    let youtube = Tweak(recipe: TweakCheck.check(TweakRecipe(name: "Y", kind: .page, scope: TweakWhere(site: "youtube.com"),
                                                             steps: [step("dark", .null)])).recipe)
    XCTAssertNil(PageTweakPlan.plan([youtube]).first?["exact"], "any other site takes its subdomains")
    XCTAssertTrue(PageTweakScript.apply("[]").contains("!t.exact && host().endsWith('.' + t.site)"))
  }

  func testWhenATweakHasStoppedWorking() {
    var health = PageTweakHealth()
    var trouble: [UUID: TweakTrouble] = [:]
    let id = UUID(), other = UUID()
    func report(_ found: Int, slow: Bool = false) -> [String: Any] { [id.uuidString: ["found": found, "targeted": true, "slow": slow]] }
    health.note(report(2), path: "https://a.example/feed", trouble: &trouble)
    XCTAssertNil(trouble[id])
    health.note(report(0), path: "https://a.example/watch", trouble: &trouble)
    health.note(report(0), path: "https://a.example/about", trouble: &trouble)
    XCTAssertNil(trouble[id], "two other pages without the thing: not yet")
    health.note(report(0), path: "https://a.example/feed", trouble: &trouble)
    XCTAssertEqual(trouble[id], .stoppedMatching, "missed on the page it last worked on")
    health.note(report(1), path: "https://a.example/feed", trouble: &trouble)
    XCTAssertNil(trouble[id], "found again")
    for page in ["/a", "/b", "/c"] { health.note(report(0), path: "https://a.example" + page, trouble: &trouble) }
    XCTAssertEqual(trouble[id], .stoppedMatching, "three misses in a row")
    health.note([other.uuidString: ["found": 0, "targeted": true, "slow": true]], path: "https://a.example/x", trouble: &trouble)
    XCTAssertEqual(trouble[other], .tooSlow)
    XCTAssertEqual(PageTweakHealth.path(URL(string: "https://a.example/feed?x=1#top")), "https://a.example/feed")
  }


}
