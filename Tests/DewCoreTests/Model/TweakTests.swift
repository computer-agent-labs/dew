import GRDB
import XCTest
@testable import DewCore

/// Tweak records: the recipe and its checks, versions, the switches, storage, sync.
@MainActor
final class TweakTests: XCTestCase {
  private let shorts = TweakRecipe(name: "No Shorts", emoji: "🩳", kind: .page, scope: TweakWhere(site: "www.youtube.com"),
                                   steps: [.object(["hide": .object(["role": .string("region"), "name": .string("Shorts")])])])

  private func recipe(_ name: String, steps: Int = 1) -> TweakRecipe {
    TweakRecipe(name: name, kind: .command, steps: Array(repeating: .object(["open": .string("https://mail.example")]), count: steps))
  }

  // MARK: Checks

  func testACheckedRecipeIsTidied() {
    let checked = TweakCheck.check(TweakRecipe(name: "  No Shorts ", emoji: "", kind: .page,
                                               scope: TweakWhere(site: "https://m.YouTube.com/feed"), steps: shorts.steps))
    XCTAssertEqual(checked.problems, [])
    XCTAssertEqual(checked.recipe.name, "No Shorts")
    XCTAssertEqual(checked.recipe.emoji, TweakRecipe.defaultEmoji)
    XCTAssertEqual(checked.recipe.scope.site, "youtube.com", "the site is its registrable domain, as agent grants use")
  }

  func testWhatACheckRefuses() {
    func problems(_ r: TweakRecipe) -> [TweakCheck.Problem] { TweakCheck.check(r).problems }
    XCTAssertEqual(problems(recipe(" ")), [.noName])
    XCTAssertEqual(problems(recipe(String(repeating: "x", count: 61))), [.nameTooLong])
    XCTAssertEqual(problems(TweakRecipe(name: "A", emoji: "AB", kind: .command, steps: recipe("A").steps)), [.emoji])
    XCTAssertEqual(problems(TweakRecipe(name: "A", emoji: "✨", kind: "window", scope: TweakWhere(), steps: recipe("A").steps)),
                   [.unknownKind("window")], "a kind this Dew doesn't know isn't kept here")
    XCTAssertEqual(problems(recipe("A", steps: 0)), [.noSteps])
    XCTAssertEqual(problems(recipe("A", steps: 41)), [.tooManySteps])
    XCTAssertEqual(problems(TweakRecipe(name: "A", kind: .command, steps: [.string("rm -rf")])), [.badStep(0)])
    XCTAssertEqual(problems(TweakRecipe(name: "A", kind: .command, steps: [.object(["a": .null, "b": .null])])), [.badStep(0)])
    XCTAssertEqual(problems(TweakRecipe(name: "A", kind: .command, steps: [.object(["Hide": .null])])), [.badStep(0)])
    XCTAssertEqual(problems(TweakRecipe(name: "A", kind: .page, steps: shorts.steps)), [.needsSite])
    for site in ["dew://settings", "file:///etc/passwd", "chrome://flags", "localhost", "a b.com"] {
      XCTAssertEqual(problems(TweakRecipe(name: "A", kind: .page, scope: TweakWhere(site: site), steps: shorts.steps)), [.site(site)], site)
    }
    let long = LiveValue.object(["open": .string("https://a.example/" + String(repeating: "x", count: 1900))])
    let big = TweakRecipe(name: "A", kind: .command, steps: [long, long, long])
    XCTAssertEqual(problems(big), [.tooLarge])
  }

  func testANameIsOneLineOfPlainText() {
    for name in ["Hide \u{202E}stroh", "Two\nlines", "Zero\u{200B}width", "\u{FEFF}BOM", "Line\u{2028}sep", "Para\u{2029}sep",
                 "Isolate \u{2066}x\u{2069}", "Embed \u{202A}x", "Tab\there", "Bell\u{7}"] {
      XCTAssertEqual(TweakCheck.check(recipe(name)).problems, [.nameCharacters], name.debugDescription)
    }
    // Format characters that real names need stay.
    for name in ["Morning ☀️ · Työ", "Hide 👩‍💻 ads", "Hide 🏴󠁧󠁢󠁳󠁣󠁴󠁿 news", "می‌خواهم", "Hy\u{00AD}phen", "☀\u{FE0F} days"] {
      XCTAssertEqual(TweakCheck.check(recipe(name)).problems, [], name.debugDescription)
    }
  }

  func testTheEmojiIsOneEmoji() {
    func ok(_ e: String) -> Bool { TweakCheck.check(TweakRecipe(name: "A", emoji: e, kind: .command, steps: recipe("A").steps)).problems.isEmpty }
    for e in ["🩳", "☀️", "1️⃣", "👩‍💻", "🇫🇷", "🏴󠁧󠁢󠁳󠁣󠁴󠁿", "👍🏽", "✨"] { XCTAssertTrue(ok(e), e) }
    for e in ["\u{202E}", "\u{FEFF}", "é", "中", "1", "©", "A", "🩳🩳", "\u{FE0F}", "\u{20E3}", "\u{200D}"] { XCTAssertFalse(ok(e), e.debugDescription) }
    // A zero-width space is trimmed away like a space: the default takes its place.
    XCTAssertEqual(TweakCheck.check(TweakRecipe(name: "A", emoji: "\u{200B}", kind: .command, steps: recipe("A").steps)).recipe.emoji, "🎚️")
  }

  func testWhatASiteMayBe() {
    XCTAssertEqual(TweakCheck.site("https://www.YouTube.com/feed"), "youtube.com")
    XCTAssertEqual(TweakCheck.site("example.com:8080"), "example.com")
    XCTAssertEqual(TweakCheck.site("alice.github.io"), "alice.github.io", "a listed hosting suffix keeps its label")
    XCTAssertEqual(TweakCheck.site("news.bbc.co.uk"), "bbc.co.uk")
    XCTAssertEqual(TweakCheck.site("bücher.de"), "xn--bcher-kva.de", "a Unicode name as its punycode")
    XCTAssertEqual(TweakCheck.site("https://bücher.de/x"), "xn--bcher-kva.de")
    XCTAssertEqual(TweakCheck.site("tweaks.localhost"), "tweaks.localhost")
    for bad in ["a..com", "-x-.com", "x-.com", ".com", "com.", "github.io", "co.uk", "1.2.3.4", "127.0.0.1", "[::1]", "localhost",
                "dew://settings", "ftp://example.com", "file:///etc", "exa mple.com", String(repeating: "a", count: 64) + ".com"] {
      XCTAssertNil(TweakCheck.site(bad), bad)
    }
  }

  func testRuleStepsHaveATypedVocabulary() throws {
    func json(_ text: String) throws -> [LiveValue] { try JSONDecoder().decode([LiveValue].self, from: Data(text.utf8)) }
    func problems(_ text: String, site: String? = "shop.example") throws -> [TweakCheck.Problem] {
      TweakCheck.check(TweakRecipe(name: "Close it", kind: .rule, scope: TweakWhere(site: site), steps: try json(text))).problems
    }
    let close = #"{"close-after-leaving": {"seconds": 5}}"#
    for when in [##"{"has": {"selector": "#state", "text": "Delivered"}}"##, ##"{"has": {"selector": ".order .state", "text": ["Delivered", "Picked up"]}}"##,
                 #"{"had": {"role": "status", "name": "Order", "text": "Open"}, "has": {"role": "status", "name": "Order", "text": "Delivered"}, "pages": "/*/orders/#"}"#,
                 #"{"has": {"selector": "[data-state=done]"}, "url": "https://www.shop.example/orders/7"}"#] {
      XCTAssertEqual(try problems("[{\"when\": \(when)}, \(close)]"), [], when)
      let step = try XCTUnwrap(RuleTweakStep(try json("[{\"when\": \(when)}]")[0]), when)
      XCTAssertEqual(RuleTweakStep(step.value), step, "kept and read back: \(when)")
    }
    // Nothing to look for, the same thing twice, an address that isn't one, and anything this Dew doesn't know: refused
    // whole, never run as something wider.
    let done = ##"{"selector": "#state", "text": "Done"}"##
    for when in ["{}", "{\"had\": \(done)}", "{\"had\": \(done), \"has\": \(done)}", ##"{"has": {"selector": "#state", "text": []}}"##,
                 #"{"has": {"role": "status", "text": "x"}}"#, "{\"has\": \(done), \"pages\": \"orders\"}", "{\"has\": \(done), \"pages\": \"/a b\"}",
                 "{\"has\": \(done), \"unless\": \"Late\"}", ##"{"has": {"selector": "#state", "text": "Done", "within": "main"}}"##,
                 "{\"has\": \(done), \"pages\": \"/orders/#\", \"url\": \"https://shop.example/help\"}"] {
      XCTAssertNil(RuleTweakStep(try json("[{\"when\": \(when)}]")[0]), when)
    }
    // Words with no one spot on the page to say them: anywhere, or the whole page.
    for has in [#""Done""#, #"{"text": "Done"}"#, #"{"role": "main", "name": "Shop", "text": "Done"}"#, #"{"selector": "body.shop", "text": "Done"}"#,
                ##"{"selector": "div > span", "text": "Done"}"##, ##"{"selector": "#state, p", "text": "Done"}"##] {
      XCTAssertNil(RuleTweakStep(try json("[{\"when\": {\"has\": \(has)}}]")[0]), has)
      XCTAssertNil(RuleTweakStep(try json("[{\"when\": {\"had\": \(has), \"has\": {\"selector\": \"#state\"}}}]")[0]), has)
      XCTAssertEqual(TweakRecipe(name: "Close it", kind: .rule, steps: try json("[{\"when\": {\"has\": \(has)}}, \(close)]")).wordsWithoutAPlace, ["Done"], has)
    }
    let when = ##"{"when": {"has": {"selector": "#state", "text": "Delivered"}}}"##
    for steps in ["[\(when)]", "[\(close)]", "[\(close), \(when)]", "[\(when), \(when), \(close)]", "[\(when), \(close), \(close)]",
                  "[\(when), {\"javascript\": \"alert(1)\"}]", "[\(when), {\"close-after-leaving\": {\"seconds\": 5.5}}]"] {
      XCTAssertFalse(try problems(steps).isEmpty, steps)
    }
    let work = UUID().uuidString
    for act in [#"{"needs-you": {}}"#, #"{"move-after-leaving": {"seconds": 5, "folder": "Done"}}"#, "{\"move-after-leaving\": {\"seconds\": 5, \"workspace\": \"\(work)\"}}",
                "{\"move-after-leaving\": {\"seconds\": 60, \"workspace\": \"\(work)\", \"folder\": \"Done\"}}"] {
      XCTAssertEqual(try problems("[\(when), \(act)]"), [], act)
      let step = try XCTUnwrap(RuleTweakStep(try json("[\(act)]")[0]), act)
      XCTAssertEqual(RuleTweakStep(step.value), step, "kept and read back: \(act)")
      XCTAssertFalse(try problems("[\(when), \(act), \(close)]").isEmpty, "one thing only: \(act)")
      XCTAssertFalse(try problems("[\(act)]").isEmpty, act)
    }
    for act in [#"{"needs-you": {"say": "Look"}}"#, #"{"move-after-leaving": {"seconds": 5}}"#, #"{"move-after-leaving": {"folder": "Done"}}"#,
                #"{"move-after-leaving": {"seconds": 5, "workspace": "Work"}}"#, #"{"move-after-leaving": {"seconds": 5, "folder": "  "}}"#,
                #"{"move-after-leaving": {"seconds": 5, "folder": "Done", "pin": true}}"#] {
      XCTAssertFalse(try problems("[\(when), \(act)]").isEmpty, act)
    }
    XCTAssertEqual(try problems("[\(when), \(close)]", site: nil), [.needsSite])
    XCTAssertFalse(try problems(#"[{"when": {"has": \#(done), "url": "https://other.example/"}}, \#(close)]"#).isEmpty, "a page of another site")
  }

  func testScopeInferenceDefaultsToEveryWorkspaceAndNarrowsWhenAsked() throws {
    let workspace = UUID()
    let url = URL(string: "https://github.com/acme/app/pull/42")!
    let repeated = try XCTUnwrap(TweakScopeInference.infer(
      request: "When my PR is merged, close it after I leave",
      site: url.absoluteString,
      currentWorkspaceID: workspace,
      currentWorkspaceTitle: "Work",
      currentPageURL: url
    ))
    XCTAssertEqual(repeated.target, .site)
    XCTAssertNil(repeated.whereToApply.workspaceID)

    let local = try XCTUnwrap(TweakScopeInference.infer(
      request: "When my PR is merged, close it here",
      site: url.absoluteString,
      currentWorkspaceID: workspace,
      currentWorkspaceTitle: "Work",
      currentPageURL: url
    ))
    XCTAssertEqual(local.whereToApply.workspaceID, workspace)

    let one = try XCTUnwrap(TweakScopeInference.infer(
      request: "Close only this page after it merges",
      site: url.absoluteString,
      currentWorkspaceID: workspace,
      currentWorkspaceTitle: "Work",
      currentPageURL: url
    ))
    XCTAssertEqual(one.target, .page)
    XCTAssertEqual(one.pageURL, url)
    XCTAssertNil(one.whereToApply.workspaceID)
    // Drafted with the words alone, it's still for this page only.
    let when = LiveValue.object(["had": .object(["text": .string("Open")]), "has": .object(["text": .string("Merged")]), "pages": .string("/*/*/pull/#")])
    let drafted = [LiveValue.object(["when": when]), RuleTweakStep.closeAfterLeaving(seconds: 5).value]
    let steps = try XCTUnwrap(RuleTweakCheck.steps(drafted, onlyFor: url))
    let kept = GitHubPullRequests.readingTheLabel(TweakRecipe(name: "x", kind: .rule, scope: one.whereToApply, steps: steps))
    XCTAssertEqual(kept.trigger?.only, url)
    XCTAssertNil(RuleTweakCheck.steps([], onlyFor: url))
  }

  func testGitHubPresetUsesTheInferredScope() throws {
    let workspace = UUID()
    let inferred = try XCTUnwrap(TweakScopeInference.infer(
      request: "When my PR is merged, close it after I leave",
      site: "github.com",
      currentWorkspaceID: workspace,
      currentWorkspaceTitle: "Work"
    ))
    let recipe = try XCTUnwrap(TweakRecipe.githubPullRequestClose(scope: inferred))
    XCTAssertEqual(recipe.name, "Close merged pull requests")
    XCTAssertEqual(recipe.scope, TweakWhere(site: "github.com"))
    XCTAssertEqual(recipe.steps.count, 2)
    XCTAssertEqual(TweakCheck.check(recipe).problems, [])
    XCTAssertEqual(recipe.trigger, GitHubPullRequests.merged())
    XCTAssertEqual(RuleTweakStep(recipe.steps[1]), .closeAfterLeaving(seconds: 5))
  }

  func testOnlyARecipeThatPassesTheCheckRuns() throws {
    let library = BrowserLibrary()
    // As sync or the database could bring them: never checked here.
    let ok = Tweak(recipe: TweakCheck.check(recipe("Fine")).recipe)
    var bad = Tweak(recipe: recipe("Fine"))
    bad.recipe.name = "Two\nlines"
    var untidy = Tweak(recipe: TweakCheck.check(shorts).recipe)
    untidy.recipe.scope.site = "www.YouTube.com"
    for t in [ok, bad, untidy] { library.takeSyncedTweak(t) }
    XCTAssertEqual(library.tweaks.count, 3, "kept, as they came")
    XCTAssertEqual(library.activeTweaks.map(\.id), [ok.id], "only the one that passes runs")
    // Changed by another sync to pass: runs.
    bad.recipe.name = "One line"
    library.takeSyncedTweak(bad)
    XCTAssertEqual(Set(library.activeTweaks.map(\.id)), [ok.id, bad.id])
  }

  func testARecipeReadsBackAsWritten() throws {
    let unknown = TweakRecipe(name: "Quiet", emoji: "🤫", kind: "window", scope: TweakWhere(site: nil, workspaceID: UUID()),
                              steps: [.object(["knob": .object(["topBar": .string("hides"), "n": .number(2)])])])
    XCTAssertEqual(TweakRecipe(value: unknown.value), unknown, "a newer Dew's kind and steps survive whole")
    // `where`, as a recipe's JSON writes it.
    let json = #"{"name":"No Shorts","emoji":"🩳","kind":"page","where":{"site":"youtube.com"},"steps":[{"hide":{"name":"Shorts"}}]}"#
    let decoded = try JSONDecoder().decode(TweakRecipe.self, from: Data(json.utf8))
    XCTAssertEqual(decoded.scope.site, "youtube.com")
    XCTAssertEqual(decoded.knownKind, .page)
  }

  // MARK: Versions

  func testATweakKeepsItsLast10Versions() {
    let library = BrowserLibrary()
    let made = try! library.addTweak(recipe("v1"), at: Date(timeIntervalSince1970: 1)).get()
    for n in 2...12 { _ = library.changeTweak(made.id, to: recipe("v\(n)"), by: n.isMultiple(of: 2) ? "Dew Agent" : "you", at: Date(timeIntervalSince1970: Double(n))) }
    let t = try! XCTUnwrap(library.tweak(withID: made.id))
    XCTAssertEqual(t.version, 12)
    XCTAssertEqual(t.recipe.name, "v12")
    XCTAssertEqual(t.versions.map(\.version), Array((3...11).reversed()), "with the current one, 10: the oldest went")
    XCTAssertEqual(t.versions.map(\.recipe.name), (3...11).reversed().map { "v\($0)" })
    XCTAssertEqual(t.versions.first?.by, "you", "version 11 was the person's")
    XCTAssertEqual(t.updatedAt, Date(timeIntervalSince1970: 12))

    // The same recipe again is no new version.
    _ = library.changeTweak(made.id, to: recipe("v12"))
    XCTAssertEqual(library.tweak(withID: made.id)?.version, 12)
  }

  func testGoingBackIsANewVersion() throws {
    let library = BrowserLibrary()
    let made = try library.addTweak(recipe("first")).get()
    _ = library.changeTweak(made.id, to: recipe("second"), by: "Dew Agent")
    let back = try XCTUnwrap(library.restoreTweak(made.id, version: 1))
    XCTAssertEqual(back.recipe.name, "first")
    XCTAssertEqual(back.version, 3)
    XCTAssertEqual(back.versions.map(\.recipe.name), ["second", "first"], "the change it undid is kept too")
    XCTAssertEqual(back.source.by, "you")
    XCTAssertNil(library.restoreTweak(made.id, version: 3), "the current version")
    XCTAssertNil(library.restoreTweak(made.id, version: 9), "a version it never had")
  }

  func testAChangeIsCheckedLikeANewTweak() throws {
    let library = BrowserLibrary()
    let made = try library.addTweak(recipe("A")).get()
    guard case .failure(let error) = library.changeTweak(made.id, to: recipe("")) else { return XCTFail("kept") }
    XCTAssertEqual(error.problems, [.noName])
    XCTAssertEqual(library.tweak(withID: made.id)?.version, 1)
    guard case .failure(let gone) = library.changeTweak(UUID(), to: recipe("B")) else { return XCTFail("kept") }
    XCTAssertTrue(gone.missing)
    guard case .failure = library.addTweak(TweakRecipe(name: "A", kind: .page, steps: shorts.steps)) else { return XCTFail("kept") }
    XCTAssertEqual(library.tweaks.count, 1)
  }

  // MARK: Switches

  func testWhatKeepsATweakFromRunning() throws {
    let library = BrowserLibrary()
    let work = Fixture.workspace("Work", in: library)
    let page = try library.addTweak(shorts).get()
    var onlyWork = recipe("Only in Work")
    onlyWork.scope.workspaceID = work.id
    let scoped = try library.addTweak(onlyWork).get()
    XCTAssertEqual(library.activeTweaks.map(\.id), [page.id, scoped.id])

    library.setTweak(page.id, on: false)
    XCTAssertEqual(library.activeTweaks.map(\.id), [scoped.id])
    library.setTweak(page.id, on: true)

    library.setAllTweaksOff(true)
    XCTAssertEqual(library.activeTweaks, [])
    XCTAssertTrue(library.tweak(withID: page.id)!.isOn, "each tweak keeps its own switch")
    library.setAllTweaksOff(false)
    XCTAssertEqual(library.activeTweaks.count, 2)

    // The ⌥ start: off for this launch, until they're turned back on.
    library.tweaksHeldThisLaunch = true
    XCTAssertTrue(library.tweaksAllOff)
    XCTAssertEqual(library.activeTweaks, [])
    library.setAllTweaksOff(false)
    XCTAssertFalse(library.tweaksHeldThisLaunch)
    XCTAssertEqual(library.activeTweaks.count, 2)

    library.addToArchivedWorkspaces(work)
    library.removeFromWorkspaces(work)
    XCTAssertEqual(library.activeTweaks.map(\.id), [page.id], "its workspace is archived")

    // A kind from a newer Dew (synced in) is kept and never runs.
    library.takeSyncedTweak(Tweak(recipe: TweakRecipe(name: "W", emoji: "🪟", kind: "window", scope: TweakWhere(), steps: shorts.steps)))
    XCTAssertEqual(library.tweaks.count, 3)
    XCTAssertEqual(library.activeTweaks.map(\.id), [page.id])
  }

  func testEveryChangeIsLogged() throws {
    let library = BrowserLibrary()
    let t = try library.addTweak(recipe("A")).get()
    XCTAssertEqual(library.changeLog.drain().tweaks, [t.id])
    library.setTweak(t.id, on: true)
    XCTAssertEqual(library.changeLog.drain().tweaks, [], "no change")
    library.setTweak(t.id, on: false)
    XCTAssertEqual(library.changeLog.drain().tweaks, [t.id])
    _ = library.changeTweak(t.id, to: recipe("B"))
    XCTAssertEqual(library.changeLog.drain().tweaks, [t.id])
    library.setAllTweaksOff(true)
    XCTAssertEqual(library.changeLog.drain().settings, [SettingKey.tweaksOff])
    library.removeTweak(id: t.id)
    XCTAssertEqual(library.changeLog.drain().tweaks, [t.id])
  }

  // MARK: Storage

  func testTweaksAreSavedAndComeBack() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let a = try library.addTweak(shorts, source: TweakSource(by: "Claude Code", whileReading: "youtube.com")).get()
    let b = try library.addTweak(recipe("Morning")).get()
    _ = library.changeTweak(b.id, to: recipe("Morning ☀️"), by: "Dew Agent")
    library.setTweak(a.id, on: false)
    library.setAllTweaksOff(true)
    store.flushSynchronously()
    await store.waitForWrites()

    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(loaded.tweaks, library.tweaks)
    XCTAssertEqual(loaded.tweaks.map(\.recipe.name), ["No Shorts", "Morning ☀️"])
    XCTAssertEqual(loaded.tweak(withID: a.id)?.source, TweakSource(by: "Claude Code", whileReading: "youtube.com"))
    XCTAssertEqual(loaded.tweak(withID: b.id)?.versions.map(\.recipe.name), ["Morning"])
    XCTAssertTrue(loaded.tweaksOff)
    XCTAssertFalse(loaded.tweaksHeldThisLaunch, "the ⌥ start is never saved")

    library.removeTweak(id: a.id)
    store.flushSynchronously()
    await store.waitForWrites()
    let count = try await db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM tweak") }
    XCTAssertEqual(count, 1)
  }

  // MARK: Settings › Tweaks

  func testTheSettingsPageWords() {
    XCTAssertEqual(TweaksSettingsText.actionTitle(picked: 0, allOff: false), "Turn off all tweaks")
    XCTAssertEqual(TweaksSettingsText.actionTitle(picked: 0, allOff: true), "Turn tweaks back on")
    XCTAssertEqual(TweaksSettingsText.actionTitle(picked: 2, allOff: true), "Remove 2 tweaks")
    XCTAssertEqual(TweaksSettingsText.intro(off: false, held: true), "Dew opened with ⌥ held, so tweaks are off until you turn them back on.")
    XCTAssertEqual(TweaksSettingsText.intro(off: true, held: true), "All tweaks are off.")

    var t = Tweak(recipe: TweakCheck.check(shorts).recipe)
    XCTAssertEqual(TweaksSettingsText.subtitle(t, workspaceTitle: nil), "Page · youtube.com")
    t = t.changed(to: t.recipe)
    t.recipe.scope.workspaceID = UUID()
    XCTAssertEqual(TweaksSettingsText.subtitle(t, workspaceTitle: "Work"), "Page · youtube.com · Only in Work · Version 2")
    XCTAssertEqual(TweaksSettingsText.subtitle(t, workspaceTitle: nil), "Page · youtube.com · Its workspace is gone · Version 2")
    t.recipe.kind = "window"
    XCTAssertTrue(TweaksSettingsText.subtitle(t, workspaceTitle: "Work").hasPrefix("Needs a newer Dew"))

    let tweaks = [Tweak(recipe: recipe("Morning")), Tweak(recipe: TweakCheck.check(shorts).recipe)]
    XCTAssertEqual(TweaksSettingsText.kinds(tweaks), ["page", "command"])
    XCTAssertEqual(TweaksSettingsText.shown(tweaks, kind: nil, search: "tube").map(\.recipe.name), ["No Shorts"], "found by site")
    XCTAssertEqual(TweaksSettingsText.shown(tweaks, kind: "command", search: "").map(\.recipe.name), ["Morning"])
    XCTAssertEqual(TweaksSettingsText.kindTitle("command"), "Commands")
  }

  func testOnlyThePersonTurnsTweaksOnAndOff() {
    XCTAssertTrue(DewAgentPolicy.isPersonOnly(.turnOffAllTweaks))
  }
}

/// Tweaks between two Macs (live sync's `tweak` records).
@MainActor
final class TweakLiveSyncTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
  }

  private let shorts = TweakRecipe(name: "No Shorts", emoji: "🩳", kind: .page, scope: TweakWhere(site: "youtube.com"),
                                   steps: [.object(["hide": .object(["role": .string("region"), "name": .string("Shorts")])])])

  func testATweakReachesTheOtherMacAndBothMacsEditsHold() async throws {
    try await a.start()
    try await b.start()
    let made = try a.library.addTweak(shorts, source: TweakSource(by: "Dew Agent", whileReading: "youtube.com")).get()
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.library.tweaks, a.library.tweaks)
    XCTAssertEqual(field(made.id, "recipe")?.object?["name"], .string("No Shorts"), "readable on the server, like link rules")

    // Off on B while A changes it: both hold (the switch and the recipe are fields of their own).
    b.library.setTweak(made.id, on: false)
    var next = shorts
    next.name = "No Shorts, anywhere"
    _ = a.library.changeTweak(made.id, to: next, by: "Dew Agent")
    try await b.round()
    try await a.round()
    try await b.round()
    for mac in [a!, b!] {
      let t = try XCTUnwrap(mac.library.tweak(withID: made.id), mac.deviceID)
      XCTAssertFalse(t.isOn, mac.deviceID)
      XCTAssertEqual(t.recipe.name, "No Shorts, anywhere", mac.deviceID)
      XCTAssertEqual(t.version, 2, mac.deviceID)
      XCTAssertEqual(t.versions.map(\.recipe.name), ["No Shorts"], mac.deviceID)
    }

    // "Turn off all tweaks" on one Mac turns them off on the other.
    a.library.setAllTweaksOff(true)
    try await a.round()
    try await b.round()
    XCTAssertTrue(b.library.tweaksOff)

    b.library.removeTweak(id: made.id)
    try await b.round()
    try await a.round()
    XCTAssertEqual(a.library.tweaks, [])
    XCTAssertFalse(a.live.state.hasPending)
    XCTAssertFalse(b.live.state.hasPending)
  }

  func testAKindANewerDewMadeSurvivesThisOne() async throws {
    try await b.start()
    let id = UUID()
    let recipe = LiveValue.object(["name": .string("Quiet top bar"), "emoji": .string("🤫"), "kind": .string("window"),
                                   "where": .object([:]), "steps": .array([.object(["knob": .object(["topBar": .string("hides")])])])])
    server.inject(LiveSyncRecords.tweak, id.uuidString, device: "mac-new", create: true,
                  fields: ["recipe": try JSONSerialization.jsonObject(with: JSONEncoder().encode(recipe)), "on": true, "version": 1,
                           "versions": [Any](), "source": ["by": "Dew Agent"], "created": 1, "updated": 1, "order": 1])
    try await b.round()
    let t = try XCTUnwrap(b.library.tweak(withID: id))
    XCTAssertNil(t.recipe.knownKind)
    // The server checks field names, not types: a version no Int holds is clamped, never a trap.
    let huge = UUID()
    server.inject(LiveSyncRecords.tweak, huge.uuidString, device: "mac-x", create: true,
                  fields: ["recipe": try JSONSerialization.jsonObject(with: JSONEncoder().encode(recipe)), "on": true, "version": 1e300,
                           "versions": [Any](), "source": ["by": "Dew Agent"], "created": 1, "updated": 1, "order": 2])
    try await b.round()
    XCTAssertEqual(b.library.tweak(withID: huge)?.version, 1_000_000)
    XCTAssertFalse(b.library.isTweakActive(t))
    // Turned off here: only the switch goes up, the recipe stays as the newer Dew wrote it.
    b.library.setTweak(id, on: false)
    try await b.round()
    XCTAssertEqual(field(id, "recipe"), recipe)
    XCTAssertEqual(field(id, "on"), .bool(false))
  }

  func testAnIncognitoWorkspacesTweakStaysHere() async throws {
    try await a.start()
    let secret = Fixture.workspace("Secret", in: a.library)
    secret.isPrivate = true
    var r = shorts
    r.scope.workspaceID = secret.id
    let t = try a.library.addTweak(r).get()
    try await a.round()
    XCTAssertNil(server.row(LiveSyncRecords.tweak, t.id.uuidString))
  }

  /// "Turn off all tweaks" with a Mac on a build from before tweaks: that build diffs its own
  /// collections as a whole and deletes what it has a row of but doesn't make. All-off is a collection it doesn't know,
  /// so it leaves it alone; and a delete of it, should one come, is let go here.
  func testAnOlderBuildLeavesAllOffAlone() async throws {
    try await a.start()
    a.library.setAllTweaksOff(true)
    try await a.round()
    let key = LiveRecordKey(LiveSyncRecords.tweakSettings, LiveSyncRecords.tweakSettingsID)
    XCTAssertEqual(field(key, "off"), .bool(true))

    // The older build: its records (no tweaks, no all-off) against the server's rows, its own collections only.
    var old = LiveSyncState()
    old.epoch = 0
    _ = LiveSyncEngine.receive(server.rows(LiveSyncRecords.tweakSettings).map(row) + server.rows(LiveSyncRecords.settings).map(row),
                               state: &old)
    var olderRecords = LiveSyncRecords.all(LiveSyncSources(library: BrowserLibrary()))
    olderRecords = olderRecords.filter { $0.key.collection != LiveSyncRecords.tweak && $0.key.collection != LiveSyncRecords.tweakSettings }
    let olderStructure = LiveSyncRecords.structure.subtracting([LiveSyncRecords.tweak, LiveSyncRecords.tweakSettings])
    _ = LiveSyncEngine.diffAll(olderRecords, collections: olderStructure, state: &old, now: 2_000_000_000_000)
    XCTAssertNil(old.pending[key.string], "nothing of all-off goes up from it")

    // A delete of it (from any Mac) is let go: this Mac keeps its value and sends it again.
    server.injectDelete(LiveSyncRecords.tweakSettings, LiveSyncRecords.tweakSettingsID, device: "mac-old", at: a.clock * 1000 + 5000)
    try await a.round(after: 10)
    XCTAssertTrue(a.library.tweaksOff, "kept here")
    try await a.round()
    XCTAssertEqual(field(key, "off"), .bool(true), "and sent again")
    XCTAssertNil(server.row(key.collection, key.id)?.deletedAt)
  }

  private func row(_ r: FakeLiveServer.Row) -> LiveRow {
    let fields = (try? JSONSerialization.data(withJSONObject: r.fields)).flatMap { try? JSONDecoder().decode(LiveFields.self, from: $0) } ?? [:]
    return LiveRow(collection: r.collection, id: r.id, seq: r.seq, device: r.device, deleted: r.deletedAt != nil, fields: fields,
                   times: r.times, deletedAt: r.deletedAt)
  }

  private func field(_ key: LiveRecordKey, _ name: String) -> LiveValue? {
    guard let any = server.row(key.collection, key.id)?.fields[name],
          let data = try? JSONSerialization.data(withJSONObject: [any], options: [.fragmentsAllowed]) else { return nil }
    return (try? JSONDecoder().decode([LiveValue].self, from: data))?.first
  }

  /// A Mac whose build had no tweaks took the other Macs' tweak records in and left them. Updated, it must apply them,
  /// not take them for tweaks deleted here (which would delete them on every Mac).
  func testAMacThatUpdatesKeepsTheTweaksItSawBefore() async throws {
    try await a.start()
    try await b.start()
    let made = try a.library.addTweak(shorts).get()
    a.library.setAllTweaksOff(true)
    try await a.round()
    try await b.round()
    try await asOlderBuild(b)
    try await b.database.writer.write { try AppDatabase.applyLearnedRecords($0, keys: AppDatabase.tweakRecordKeys) }
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.library.tweaks.map(\.id), [made.id])
    XCTAssertTrue(b.library.tweaksOff)
    XCTAssertEqual(a.library.tweaks.map(\.id), [made.id])
    XCTAssertNil(server.row(LiveSyncRecords.tweak, made.id.uuidString)?.deletedAt)
    XCTAssertNotNil(server.row(LiveSyncRecords.tweak, made.id.uuidString))
  }

  /// Without `v8-tweaks`' fix, the same update deletes the tweak everywhere: what the test above guards against.
  func testWithoutTheFixAnUpdateWouldDeleteThem() async throws {
    try await a.start()
    try await b.start()
    let made = try a.library.addTweak(shorts).get()
    try await a.round()
    try await b.round()
    try await asOlderBuild(b)
    try await b.relaunch()
    try await b.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.tweak, made.id.uuidString)?.deletedAt)
  }

  /// A field of a tweak's row on the server, as a value.
  private func field(_ id: UUID, _ name: String) -> LiveValue? {
    guard let any = server.row(LiveSyncRecords.tweak, id.uuidString)?.fields[name],
          let data = try? JSONSerialization.data(withJSONObject: [any], options: [.fragmentsAllowed]) else { return nil }
    return (try? JSONDecoder().decode([LiveValue].self, from: data))?.first
  }

  /// What an older build leaves: the records' rows in live sync's state, applied, and nothing of them in the model.
  private func asOlderBuild(_ mac: LiveMac) async throws {
    mac.session.flushSynchronously()
    await mac.session.waitForWrites()
    try await mac.database.writer.write { db in
      try db.execute(sql: "DELETE FROM tweak")
      try db.execute(sql: "DELETE FROM setting WHERE key = ?", arguments: [SettingKey.tweaksOff])
      let applied = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM liveRecord WHERE key LIKE 'tweak/%' AND unapplied = 0 AND base IS NOT NULL")
      XCTAssertEqual(applied, 1)
    }
  }
}
