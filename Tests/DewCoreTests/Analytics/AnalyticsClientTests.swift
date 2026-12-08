import XCTest
@testable import DewCore

/// Usage analytics (docs/analytics.md): what is sent, as whom, when nothing is, and that the public list is the code's.
@MainActor
final class AnalyticsClientTests: XCTestCase {
  private var suite: String!
  private var defaults: UserDefaults!
  private var transport: FakeDewTransport!
  private var account: String?
  private var on = true
  private var privateInFront = false
  private var doer = AnalyticsActor.person
  private var date = Date(timeIntervalSince1970: 1_794_000_000)

  override func setUp() async throws {
    suite = "analytics-\(UUID())"
    defaults = UserDefaults(suiteName: suite)!
    transport = FakeDewTransport()
    transport.set("POST", "/batch", .json(["status": 1]))
    account = nil
    on = true
    privateInFront = false
    doer = .person
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suite)
    Analytics.client = nil
  }

  func makeClient(queueFile: URL? = nil, saveDelay: Duration? = nil) -> AnalyticsClient {
    var config = AnalyticsClient.Config(projectKey: "phc_test", host: URL(string: "https://ph.test")!, appVersion: "0.1.2", appBuild: "34",
                                        osVersion: "26.1.0", macModel: "Mac16,1")
    if let saveDelay { config.saveDelay = saveDelay }
    let client = AnalyticsClient(config: config, transport: transport, defaults: defaults, queueFile: queueFile)
    client.isOn = { [unowned self] in self.on }
    client.accountID = { [unowned self] in self.account }
    client.isPrivate = { [unowned self] in self.privateInFront }
    client.now = { [unowned self] in self.date }
    client.calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    return client
  }

  /// Every event the batches carried, in order.
  private var sent: [[String: Any]] {
    transport.requests("POST", "/batch").flatMap { $0.jsonBody?["batch"] as? [[String: Any]] ?? [] }
  }
  private func names(_ events: [[String: Any]]) -> [String] { events.compactMap { $0["event"] as? String } }
  private func properties(_ event: [String: Any]) -> [String: Any] { event["properties"] as? [String: Any] ?? [:] }

  // MARK: What goes, and how

  func testAnEventGoesToTheProjectAsABatchWithTheBuildOnIt() async throws {
    let client = makeClient()
    account = "user_1"
    client.capture(.commandUsed("pinMainPage", source: .shortcut))
    await client.flush()

    let request = try XCTUnwrap(transport.requests("POST", "/batch").first)
    XCTAssertEqual(request.url?.absoluteString, "https://ph.test/batch/")
    XCTAssertEqual(request.jsonBody?["api_key"] as? String, "phc_test")
    let event = try XCTUnwrap(sent.last)
    XCTAssertEqual(event["event"] as? String, "command_used")
    XCTAssertEqual(event["distinct_id"] as? String, "user_1", "by the account when signed in")
    XCTAssertNotNil(event["uuid"], "a retry isn't counted twice")
    XCTAssertEqual(event["timestamp"] as? String, "2026-11-06T21:20:00.000Z")
    let p = properties(event)
    XCTAssertEqual(p["command"] as? String, "pinMainPage")
    XCTAssertEqual(p["source"] as? String, "shortcut")
    XCTAssertEqual(p["$app_version"] as? String, "0.1.2")
    XCTAssertEqual(p["$app_build"] as? String, "34")
    XCTAssertEqual(p["$os_version"] as? String, "26.1.0")
    XCTAssertEqual(p["signed_in"] as? Bool, true)
    XCTAssertEqual(p["by"] as? String, "person")
    XCTAssertNil(p["$set"], "only the daily snapshot says anything about the person")
    XCTAssertTrue(client.queue.isEmpty)
  }

  func testEventsGoWithoutWaitingOnceEnoughWait() async throws {
    let client = makeClient()
    for _ in 0..<client.config.flushAt { client.capture(.pageClosed) }
    try await waitUntil { self.sent.count == client.config.flushAt }
    XCTAssertEqual(sent.count, client.config.flushAt)
  }

  // MARK: As whom

  func testSignedOutEventsCarryThisMacsIdAndJoinTheAccountAtSignIn() async throws {
    let client = makeClient()
    client.capture(.appLaunched(first: true))
    let anonymous = try XCTUnwrap(defaults.string(forKey: AnalyticsClient.Keys.anonymousID))
    account = "user_1"
    client.capture(.signedIn(method: "google"))
    client.capture(.pageClosed)
    client.becameActive()
    await client.flush()

    XCTAssertEqual(names(sent), ["app_launched", "$identify", "signed_in", "page_closed", "active_day"],
                   "joined once, before the account's first event")
    XCTAssertNil(properties(sent[3])["$set"], "not on every event")
    XCTAssertEqual(sent[0]["distinct_id"] as? String, anonymous)
    XCTAssertEqual(properties(sent[0])["signed_in"] as? Bool, false)
    XCTAssertEqual(sent[1]["distinct_id"] as? String, "user_1")
    XCTAssertEqual(properties(sent[1])["$anon_distinct_id"] as? String, anonymous)
    XCTAssertNil(properties(sent[0])["$set"], "nothing of the account on what the Mac sent signed out")
    XCTAssertEqual(sent[3]["distinct_id"] as? String, "user_1")

    // The id is the only link to the account: no email or name, and what the account's person kept from earlier builds
    // is cleared as it joins and with each day's snapshot, so PostHog stops copying it onto new events.
    for event in sent {
      let p = properties(event)
      let set = p["$set"] as? [String: Any] ?? [:]
      for key in ["email", "name"] { XCTAssertNil(p[key] ?? set[key], "\(event["event"] ?? "") carries no \(key)") }
    }
    XCTAssertEqual(properties(sent[1])["$unset"] as? [String], ["email", "name"], "cleared as the account joins")
    XCTAssertEqual(properties(sent[4])["$unset"] as? [String], ["email", "name"], "and with each day's snapshot")
    XCTAssertEqual((properties(sent[4])["$set"] as? [String: Any])?["app_build"] as? String, "34", "the snapshot still goes")
    XCTAssertEqual(sent.filter { properties($0)["$unset"] != nil }.count, 2, "only when this Mac speaks for the account's person")
  }

  func testSigningOutStartsANewAnonymousIdSoTheNextPersonIsntTheLastAccount() async throws {
    let client = makeClient()
    account = "user_1"
    client.capture(.signedOut)
    let first = try XCTUnwrap(defaults.string(forKey: AnalyticsClient.Keys.anonymousID))
    account = nil
    client.capture(.pageClosed)
    let second = try XCTUnwrap(defaults.string(forKey: AnalyticsClient.Keys.anonymousID))
    XCTAssertNotEqual(first, second)
    account = "user_2"
    client.capture(.pageClosed)
    await client.flush()

    XCTAssertEqual(names(sent), ["$identify", "signed_out", "page_closed", "$identify", "page_closed"])
    XCTAssertEqual(sent[1]["distinct_id"] as? String, "user_1", "the sign-out is the account's own event")
    XCTAssertEqual(sent[2]["distinct_id"] as? String, second)
    XCTAssertEqual(properties(sent[3])["$anon_distinct_id"] as? String, second, "the second account never takes the first's id")
    let devices = Set(sent.compactMap { properties($0)["$device_id"] as? String })
    XCTAssertEqual(devices.count, 1, "the Mac's own id stays through sign-ins and sign-outs, so one person's Macs are told apart")
    XCTAssertNotEqual(devices.first, first)
    XCTAssertNotEqual(devices.first, second)
  }

  func testAnotherAccountRightAfterOneNeverJoinsTheFirstsAnonymousId() async throws {
    let client = makeClient()
    account = "user_1"
    client.capture(.pageClosed)
    let first = try XCTUnwrap(defaults.string(forKey: AnalyticsClient.Keys.anonymousID))
    account = "user_2"
    client.capture(.pageClosed)
    await client.flush()
    let identify = try XCTUnwrap(sent.last { $0["distinct_id"] as? String == "user_2" && $0["event"] as? String == "$identify" })
    XCTAssertNotEqual(properties(identify)["$anon_distinct_id"] as? String, first)
  }

  // MARK: When nothing goes

  func testOffNothingIsQueuedOrSent() async {
    let client = makeClient()
    on = false
    client.launched()
    client.becameActive()
    client.capture(.pageClosed)
    await client.flush()
    XCTAssertTrue(client.queue.isEmpty)
    XCTAssertTrue(sent.isEmpty)
    XCTAssertNil(defaults.string(forKey: AnalyticsClient.Keys.lastActiveDay), "an off day isn't marked as told")
  }

  func testTurningItOffHereSendsWhatWaitedThenSaysSoOnce() async throws {
    let client = makeClient()
    client.capture(.setupPageShown("look"))
    account = "user_1"
    client.capture(.pageClosed)
    on = false
    client.switchChanged()
    client.switchChanged()   // asked to turn off again while off (`dew settings`): nothing more
    // Sent now (the switch's own send, or this one: whichever runs first sends it all).
    await client.flush()
    XCTAssertEqual(names(sent), ["setup_page_shown", "$identify", "page_closed", "analytics_turned_off"],
                   "what waited goes, setup's events and the sign-in's join with it, so the turn-off is linked to them")
    XCTAssertEqual(sent.last?["distinct_id"] as? String, "user_1")
    client.capture(.pageClosed)
    client.becameActive()
    XCTAssertTrue(client.queue.isEmpty, "nothing after the off is queued")
    await client.flush()
    XCTAssertEqual(sent.count, 4)
    XCTAssertNil(defaults.object(forKey: AnalyticsClient.Keys.sendingAfterOff), "all sent: nothing left to go while off")
  }

  func testATurnOffHereThatCouldntGoYetGoesAtTheNextLaunch() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("analytics-queue-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    var client = makeClient(queueFile: file)
    account = "user_1"
    client.capture(.pageClosed)
    transport.offline = true
    on = false
    client.switchChanged()
    await client.flush()
    XCTAssertEqual(names(client.queue), ["$identify", "page_closed", "analytics_turned_off"], "offline: kept for the retry")
    client.suspend()

    // Quit before it went; opened again offline-no-more, still off.
    transport.offline = false
    let tried = sent.count
    client = makeClient(queueFile: file)
    client.launched()
    await client.flush()
    XCTAssertEqual(names(Array(sent.dropFirst(tried))), ["$identify", "page_closed", "analytics_turned_off"])
    XCTAssertTrue(client.queue.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    XCTAssertNil(defaults.object(forKey: AnalyticsClient.Keys.sendingAfterOff))
  }

  func testATurnOffHereUndoneBeforeItWentDoesntKeepALaterSyncedOffsQueue() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("analytics-queue-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    var client = makeClient(queueFile: file)
    client.capture(.pageClosed)
    transport.offline = true
    on = false
    client.switchChanged()
    await client.flush()
    on = true
    client.capture(.pageClosed)
    client.suspend()
    // Turned off on another Mac while this one was closed: what waits here is dropped, as for any synced off.
    on = false
    transport.offline = false
    let tried = sent.count
    client = makeClient(queueFile: file)
    client.launched()
    await client.flush()
    XCTAssertEqual(sent.count, tried)
    XCTAssertTrue(client.queue.isEmpty)
  }

  func testAnOffThatCameFromAnotherMacStopsWhatWaitsHereToo() async {
    // Sync writes the switch without telling the client: the next look (a send, an event) follows it.
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("analytics-queue-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let client = makeClient(queueFile: file)
    client.capture(.pageClosed)
    client.capture(.pageClosed)
    client.suspend()
    on = false
    client.capture(.pageClosed)
    XCTAssertTrue(makeClient(queueFile: file).queue.isEmpty, "off the disk at once: turned back on, a crash never sends it")
    await client.flush()
    XCTAssertTrue(sent.isEmpty, "what waited isn't sent, and nothing is said here: the Mac it was turned off on said it")
    XCTAssertTrue(client.queue.isEmpty)
  }

  func testTurnedOffWhileABatchIsOnItsWayStillSaysSo() async throws {
    let client = makeClient()
    client.capture(.pageClosed)
    let (held, release) = AsyncStream<Void>.makeStream()
    transport.gate = { _ in for await _ in held {} }
    let sending = Task { await client.flush() }
    while transport.requests("POST", "/batch").isEmpty { await Task.yield() }
    on = false
    client.switchChanged()
    release.finish()
    await sending.value
    XCTAssertEqual(names(sent), ["page_closed", "analytics_turned_off"],
                   "the answer to the batch on its way doesn't take the last event with it")
    XCTAssertTrue(client.queue.isEmpty)
  }

  func testOffSinceBeforeThisLaunchDropsWhatAnEarlierLaunchLeftAndSaysNothing() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("analytics-queue-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    var client = makeClient(queueFile: file)
    client.capture(.pageClosed)
    client.suspend()
    on = false
    client = makeClient(queueFile: file)
    client.launched()
    await client.flush()
    XCTAssertTrue(sent.isEmpty, "an off by sync while closed, or set during a DO_NOT_TRACK launch (no client), drops what waited")
    XCTAssertTrue(client.queue.isEmpty)
  }

  // MARK: Who did it, and what repeats

  func testWhatAnAgentOrDewAgentDoesIsNotCountedAsThePersons() async {
    let client = makeClient()
    client.actor = { [unowned self] in self.doer }
    client.capture(.pageClosed)
    doer = .agent
    client.capture(.pageClosed)
    doer = .dewAgent
    client.capture(.pageClosed)
    // An agent's question to Dew Agent ends later, with nothing of the agent's running: the event says whose it was.
    doer = .person
    client.capture(AnalyticsEvent("page_closed", by: .agent))
    await client.flush()
    XCTAssertEqual(sent.map { properties($0)["by"] as? String }, ["person", "agent", "dew_agent", "agent"])
  }

  func testWhatIsPressedAllDayIsSentOnceADayPerCommandAndSource() async {
    let client = makeClient()
    for _ in 0..<5 { client.capture(.commandUsed(.smoothScrollDown, source: .shortcut)) }
    client.capture(.commandUsed(.smoothScrollDown, source: .menu))
    client.capture(.commandUsed(.nextPage, source: .shortcut))
    for _ in 0..<2 { client.capture(.commandUsed(.pinMainPage, source: .shortcut)) }
    client.capture(.agentActiveDay(agent: "codex"))
    client.capture(.agentActiveDay(agent: "codex"))
    date = date.addingTimeInterval(3 * 60 * 60)   // the next day
    client.capture(.commandUsed(.smoothScrollDown, source: .shortcut))
    await client.flush()
    XCTAssertEqual(sent.map { properties($0)["command"] as? String ?? $0["event"] as? String },
                   ["doc.smoothScrollDown", "doc.smoothScrollDown", CommandID.nextPage.rawValue, "pinMainPage", "pinMainPage",
                    "agent_active_day", "doc.smoothScrollDown"])
    XCTAssertEqual(properties(sent[0])["once_a_day"] as? Bool, true)
    XCTAssertEqual(properties(sent[3])["once_a_day"] as? Bool, false)
  }

  func testASignInWhoseDataOpensNextIsThatAccountsEventIfItsOwnSwitchIsOn() async {
    let client = makeClient()
    client.capture(.pageClosed)
    client.capture(.signedIn(method: "google"), asAccount: "user_9")
    XCTAssertEqual(client.queue.count, 1, "not while the switch open is another account's")
    client.dataOpened()
    await client.flush()
    XCTAssertEqual(names(sent), ["page_closed", "signed_in"])
    XCTAssertEqual(sent.last?["distinct_id"] as? String, "user_9")
    XCTAssertNil(defaults.string(forKey: AnalyticsClient.Keys.identifiedAs), "joined at its first event in its data, not now")

    // An account that turned sharing off: its data's switch decides. Nothing changed there, so nothing is said either.
    client.capture(.signedIn(method: "google"), asAccount: "user_off")
    on = false
    client.dataOpened()
    await client.flush()
    XCTAssertEqual(names(sent), ["page_closed", "signed_in"])
    XCTAssertTrue(client.queue.isEmpty)

    // Data on its way out that sync had turned off: what it left waiting doesn't go with the next account's events.
    on = true
    client.dataOpened()
    client.capture(.pageClosed)
    on = false
    client.capture(.signedIn(method: "google"), asAccount: "user_9")
    on = true
    client.dataOpened()
    await client.flush()
    XCTAssertEqual(names(sent), ["page_closed", "signed_in", "signed_in"])
  }

  func testWithAPrivateWorkspaceInFrontOnlyTheAppsOwnLifeIsSent() async {
    let client = makeClient()
    privateInFront = true
    client.capture(.commandUsed("goBack", source: .shortcut))
    client.capture(.lazySearchUsed(result: "search"))
    client.capture(.pageCreated(kind: "page", inSide: false))
    client.capture(.appLaunched(first: false))
    await client.flush()
    XCTAssertEqual(names(sent), ["app_launched"])
  }

  func testDoNotTrackInTheEnvironmentTurnsAnalyticsOffForTheLaunch() {
    for value in ["1", "true", "TRUE", "yes", " 1 "] {
      XCTAssertTrue(AnalyticsClient.Config.doNotTrack(["DO_NOT_TRACK": value]), value)
    }
    for value in ["", "0", "false", "False"] {
      XCTAssertFalse(AnalyticsClient.Config.doNotTrack(["DO_NOT_TRACK": value]), "\"\(value)\" is not a yes")
    }
    XCTAssertFalse(AnalyticsClient.Config.doNotTrack([:]))
  }

  /// The project key a build carries (`DewPostHogKey`): a build without one, or with the setting left unexpanded, has
  /// none, so no client is made and nothing is sent.
  func testABuildsProjectKeyIsOnlyARealOne() {
    let rows: [(String, Any?, String)] = [
      ("missing", nil, ""),
      ("empty", "", ""),
      ("whitespace", "  \n", ""),
      ("unexpanded", "$(DEW_POSTHOG_KEY)", ""),
      ("not text", 42, ""),
      ("a key", " phc_test ", "phc_test"),
    ]
    for (name, value, expected) in rows {
      let info: [String: Any] = value.map { ["DewPostHogKey": $0] } ?? [:]
      XCTAssertEqual(AnalyticsClient.Config.bundledProjectKey(info: info), expected, name)
    }
  }

  func testNothingIsBuiltOrSentWithoutAClient() {
    Analytics.client = nil
    var built = false
    Analytics.capture({ built = true; return AnalyticsEvent.pageClosed }())
    XCTAssertFalse(built)
  }

  // MARK: The app's life

  func testALaunchTellsTheLaunchTheDayAndABuildChange() async {
    var client = makeClient()
    client.who = { var w = AnalyticsWho(); w.workspaces = 4; w.pages = 31; w.searchEngine = "google"; return w }
    client.launched()
    await client.flush()
    XCTAssertEqual(names(sent), ["app_launched", "active_day"])
    XCTAssertEqual(properties(sent[0])["first_launch"] as? Bool, true)
    let who = properties(sent[1])["$set"] as? [String: Any]
    XCTAssertEqual(who?["workspaces"] as? Int, 4)
    XCTAssertEqual(who?["pages"] as? Int, 31)
    XCTAssertEqual(who?["search_engine"] as? String, "google")
    XCTAssertEqual(who?["app_version"] as? String, "0.1.2")
    XCTAssertEqual(who?["mac_model"] as? String, "Mac16,1")
    XCTAssertNil(properties(sent[1])["$unset"], "signed out: this Mac's anonymous person never had an email or name to clear")

    // The same day again: the launch only. Another build: says so.
    defaults.set("33", forKey: AnalyticsClient.Keys.lastBuild)
    client = makeClient()
    client.launched()
    await client.flush()
    XCTAssertEqual(names(Array(sent.dropFirst(2))), ["app_launched", "app_updated"])
    XCTAssertEqual(properties(sent[2])["first_launch"] as? Bool, false)
    XCTAssertEqual(properties(sent[3])["from_build"] as? String, "33")
    XCTAssertEqual(properties(sent[3])["to_build"] as? String, "34")
  }

  func testActiveDayIsOncePerCalendarDay() async {
    let client = makeClient()
    client.becameActive()
    client.becameActive()
    date = date.addingTimeInterval(60 * 60)   // 22:20 the same day
    client.becameActive()
    date = date.addingTimeInterval(2 * 60 * 60)   // 00:20 the next day
    client.becameActive()
    await client.flush()
    XCTAssertEqual(names(sent), ["active_day", "active_day"])
  }

  // MARK: Offline, and across launches

  func testWhatCouldntBeSentStaysAndGoesLater() async {
    let client = makeClient()
    transport.offline = true
    client.capture(.pageClosed)
    await client.flush()
    XCTAssertEqual(client.queue.count, 1)
    transport.offline = false
    await client.flush()
    XCTAssertTrue(client.queue.isEmpty)
    // Two tries (the fake records the one that never reached a server too), the same event both times.
    let tries = transport.requests("POST", "/batch").map { $0.jsonBody?["batch"] as? [[String: Any]] ?? [] }
    XCTAssertEqual(tries.map(names), [["page_closed"], ["page_closed"]])
    XCTAssertEqual(tries.first?.first?["uuid"] as? String, tries.last?.first?["uuid"] as? String, "the same id, so PostHog counts it once")
  }

  func testABatchPostHogRefusesIsDroppedAndAServerErrorIsKept() async {
    let client = makeClient()
    transport.set("POST", "/batch", .json(["error": "bad"], status: 400))
    client.capture(.pageClosed)
    await client.flush()
    XCTAssertTrue(client.queue.isEmpty, "refused for good: it would be refused again")
    transport.set("POST", "/batch", .json(["error": "down"], status: 503))
    client.capture(.pageClosed)
    await client.flush()
    XCTAssertEqual(client.queue.count, 1)
  }

  func testTheQueueIsCappedOldestFirst() {
    let client = makeClient()
    transport.offline = true
    for i in 0..<(client.config.queueLimit + 5) { client.capture(.commandUsed(CommandID("c\(i)"), source: .button)) }
    XCTAssertEqual(client.queue.count, client.config.queueLimit)
    XCTAssertEqual((client.queue.first?["properties"] as? [String: Any])?["command"] as? String, "c5")
  }

  func testEventsGoAnHourAfterTheOldestWaitingEvenAcrossShortLaunches() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("analytics-queue-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let made = date
    var client = makeClient(queueFile: file)
    client.capture(.pageClosed)
    XCTAssertEqual(client.sendDue, made + 3600, "an hour, not half a minute")
    date = made + 600
    client.capture(.pageClosed)
    XCTAssertEqual(client.sendDue, made + 3600, "a later event doesn't push the hour back")
    client.suspend()

    // Dew quit after ten minutes and opens two hours later: what the last launch left is overdue, so it goes now
    // instead of starting another hour.
    date = made + 7200
    client = makeClient(queueFile: file)
    XCTAssertLessThanOrEqual(try XCTUnwrap(client.sendDue), date)
  }

  func testAFailedTryWaitsForTheRetryNotTheNextEvent() async throws {
    let client = makeClient()
    transport.offline = true
    client.capture(.pageClosed)
    date += 7200
    await client.flush()
    XCTAssertEqual(client.sendDue, date + 300, "offline: one try every five minutes")
    client.capture(.pageClosed)
    XCTAssertEqual(client.sendDue, date + 300, "a new event doesn't try again at once")
    transport.offline = false
    await client.flush()
    XCTAssertNil(client.sendDue, "sent: nothing waits")

    // A busy hour's early send that fails: the next try is five minutes on, not at the hour of what's just been made.
    transport.offline = true
    for _ in 0..<client.config.flushAt { client.capture(.pageClosed) }
    try await waitUntil { client.sendDue == self.date + 300 }
  }

  func testWhatWaitsIsOnDiskWithoutAQuitSoACrashKeepsIt() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("analytics-queue-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let client = makeClient(queueFile: file, saveDelay: .zero)
    client.capture(.pageClosed)
    // A crash here: no suspend. The next launch still has it.
    XCTAssertEqual(makeClient(queueFile: file).queue.count, 1)

    client.capture(.pageClosed)
    await client.flush()
    XCTAssertEqual(names(sent), ["page_closed", "page_closed"])
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "sent: off the disk, so a crash doesn't send it twice")
  }

  func testWhatWaitedAtQuitGoesAtTheNextLaunch() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("analytics-queue-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    var client = makeClient(queueFile: file)
    client.capture(.pageClosed)
    client.suspend()
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    client = makeClient(queueFile: file)
    XCTAssertEqual(client.queue.count, 1)
    XCTAssertEqual(makeClient(queueFile: file).queue.count, 1, "a crash before it's sent still keeps it")
    await client.flush()
    XCTAssertEqual(names(sent), ["page_closed"])
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "sent: off the disk, so it isn't sent twice")
  }

  // MARK: The list

  func testEveryEventIsInTheListAndThePublicPage() throws {
    let made: [AnalyticsEvent] = [
      .appLaunched(first: true), .activeDay(who: AnalyticsWho()), .appUpdated(fromBuild: "1", toBuild: "2"), .analyticsTurnedOff,
      .signedIn(method: "apple"), .signedOut, .setupPageShown("look"), .setupFinished(short: false), .defaultBrowserSet(from: "setup"),
      .importFinished(BrowserImportSummary(browser: .arc)), .reportSent(kind: "idea"), .commandUsed("x", source: .menu),
      .lazySearchUsed(result: "page"), .settingChanged("pagePreviews", on: false), .pageCreated(kind: "page", inSide: true), .pageClosed,
      .pagePinChanged(pinned: true), .pagePinChanged(pinned: false), .pageMovedToWorkspace, .splitViewOpened,
      .miniWindowOpened(fromOtherApp: false), .peekOpened, .folderCreated(divider: false), .folderMarkedDone(pages: 2),
      .favoriteAdded(from: "page"), .favoriteRemoved, .favoriteOpened,
      .workspaceCleanedUp(pages: 3), .focusModeChanged(on: true), .pictureInPictureUsed, .downloadStarted,
      .workspaceCreated(isPrivate: false), .workspaceDeleted, .workspaceArchived, .extensionInstalled, .extensionRemoved,
      .passwordSaved, .passwordFilled, .cardFilled, .suggestionAnswered(kind: "address-in-title-bar", answer: "taken"),
      .tweakAdded(kind: "page"), .agentActiveDay(agent: "claude-code"),
      .encryptionTurnedOn(from: "settings"), .encryptionFinished(seconds: 40), .syncKeyJoined(method: "icloud"),
      .updateNoWayUp(fromBuild: "200", floor: 280),
    ]
    XCTAssertEqual(Set(made.map(\.name)), Set(AnalyticsEvent.baseCatalogue.map(\.name)), "the list and the events are the same")
    // With the private side's events, when this build has them (`DewExtras`).
    let listed = AnalyticsEvent.catalogue.map(\.name)
    XCTAssertEqual(listed.count, Set(listed).count, "each once")
    // Setup's "What Dew shares": every event in one of its groups, once.
    let grouped = AnalyticsDisclosure.sent.flatMap(\.events)
    XCTAssertEqual(Set(grouped), Set(listed), "What Dew shares names every event, and only real ones")
    XCTAssertEqual(grouped.count, Set(grouped).count, "each event in one group")
    for group in AnalyticsDisclosure.sent {
      XCTAssertLessThanOrEqual(group.detail.split(separator: " ").count, 5, "Setup's \(group.title) says it in five words at most")
    }

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let page = try String(contentsOf: root.appendingPathComponent("docs/analytics.md"), encoding: .utf8)
    for entry in AnalyticsEvent.baseCatalogue {
      XCTAssertTrue(page.contains("| `\(entry.name)` | \(entry.when.capitalizingFirstLetter()) | \(entry.carries.capitalizingFirstLetter()) |"),
                    "docs/analytics.md doesn't have \(entry.name)'s line as the code has it")
    }
  }

  func testACommandOfThePersonsOwnIsNeverNamed() {
    let client = makeClient()
    Analytics.client = client
    let env = CommandEnvironment(context: PreviewCommandContext(), settingsPersistence: InMemorySettingsPersistence())
    env.run(UserCommands.id(UUID()))
    env.run(.goBack, keyboardShortcut: true)
    env.performMenuCommand(.goForward, keyEvent: nil)
    let commands = client.queue.map { ($0["properties"] as? [String: Any])?["command"] as? String }
    let sources = client.queue.map { ($0["properties"] as? [String: Any])?["source"] as? String }
    XCTAssertEqual(commands, ["custom", "goBack", "goForward"])
    XCTAssertEqual(sources, ["button", "shortcut", "menu"])
  }

  private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<200 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("timed out")
  }
}
