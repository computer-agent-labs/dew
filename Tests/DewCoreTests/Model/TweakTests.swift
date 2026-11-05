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
    let big = TweakRecipe(name: "A", kind: .command, steps: [.object(["open": .string(String(repeating: "x", count: 5000))])])
    XCTAssertEqual(problems(big), [.tooLarge])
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
    XCTAssertEqual(TweaksPreferencesView.actionTitle(picked: 0, allOff: false), "Turn off all tweaks")
    XCTAssertEqual(TweaksPreferencesView.actionTitle(picked: 0, allOff: true), "Turn tweaks back on")
    XCTAssertEqual(TweaksPreferencesView.actionTitle(picked: 2, allOff: true), "Remove 2 tweaks")
    XCTAssertEqual(TweaksPreferencesView.intro(off: false, held: true), "Dew opened with ⌥ held, so tweaks are off until you turn them back on.")
    XCTAssertEqual(TweaksPreferencesView.intro(off: true, held: true), "All tweaks are off. Turn them back on below.")

    var t = Tweak(recipe: TweakCheck.check(shorts).recipe)
    XCTAssertEqual(TweaksPreferencesView.subtitle(t, workspaceTitle: nil), "Page · youtube.com")
    t = t.changed(to: t.recipe)
    t.recipe.scope.workspaceID = UUID()
    XCTAssertEqual(TweaksPreferencesView.subtitle(t, workspaceTitle: "Work"), "Page · youtube.com · Only in Work · Version 2")
    XCTAssertEqual(TweaksPreferencesView.subtitle(t, workspaceTitle: nil), "Page · youtube.com · Its workspace is gone · Version 2")
    t.recipe.kind = "window"
    XCTAssertTrue(TweaksPreferencesView.subtitle(t, workspaceTitle: "Work").hasPrefix("Needs a newer Dew"))

    let tweaks = [Tweak(recipe: recipe("Morning")), Tweak(recipe: TweakCheck.check(shorts).recipe)]
    XCTAssertEqual(TweaksPreferencesView.kinds(tweaks), ["page", "command"])
    XCTAssertEqual(TweaksPreferencesView.shown(tweaks, kind: nil, search: "tube").map(\.recipe.name), ["No Shorts"], "found by site")
    XCTAssertEqual(TweaksPreferencesView.shown(tweaks, kind: "command", search: "").map(\.recipe.name), ["Morning"])
    XCTAssertEqual(TweaksPreferencesView.kindTitle("command"), "Commands")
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
                                   steps: [.object(["hide": .object(["name": .string("Shorts")])])])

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
    try await b.database.writer.write { try AppDatabase.applyLearnedRecords($0, keys: "key LIKE 'tweak/%' OR key = 'settings/tweaks'") }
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
