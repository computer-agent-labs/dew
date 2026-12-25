import XCTest
@testable import DewCore

/// The server's minimum build (server `lib/minBuild.ts`): what every request says it is, the 426 that refuses a build
/// below it, and when this Dew downloads or blocks (`MinimumBuild`).
@MainActor
final class MinimumBuildTests: XCTestCase {
  private let refused: [String: Any] = ["error": ["code": "app_update_required", "minBuild": 245,
                                                  "message": "This version of Dew is too old. Update Dew to keep using it."]]

  func testTheStepOnlyBlocksWithAnUpdateDownloadedThatCanBeInstalledHere() {
    typealias Row = (current: Int?, min: Int?, ready: Bool, install: Bool, tried: Bool, step: MinimumBuild.Step, why: String)
    let rows: [Row] = [
      (200, nil, true, true, false, .none, "no answer from the server: nothing"),
      (nil, 245, true, true, false, .none, "a local build or test run is never held back"),
      (245, 245, true, true, false, .none, "at the minimum"),
      (300, 245, true, true, false, .none, "above it"),
      (200, 245, false, true, false, .download, "below it with nothing downloaded: download"),
      (200, 245, true, false, false, .download, "downloaded but not installable here (an administrator, the disk image)"),
      (200, 245, true, true, true, .download, "Update Dew already chosen on this build: no block this launch"),
      (200, 245, true, true, false, .block, "below it, downloaded, installable: block"),
    ]
    for row in rows {
      XCTAssertEqual(MinimumBuild.step(currentBuild: row.current, minBuild: row.min, updateReady: row.ready, canInstall: row.install,
                                       triedAtLaunch: row.tried), row.step, row.why)
    }
  }

  func testTheLoopGuardHoldsOnlyOnTheBuildItWasChosenOn() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: TestDefaults.name("MinimumBuildTests-")))
    XCTAssertFalse(MinimumBuild.triedAtLaunch(currentBuild: 200, defaults: defaults))
    defaults.set(200, forKey: MinimumBuild.triedKey)
    XCTAssertTrue(MinimumBuild.triedAtLaunch(currentBuild: 200, defaults: defaults), "relaunched on the same build: the install didn't take")
    XCTAssertTrue(MinimumBuild.triedAtLaunch(currentBuild: 200, defaults: defaults), "and every launch of that build")
    XCTAssertFalse(MinimumBuild.triedAtLaunch(currentBuild: 250, defaults: defaults), "updated: the mark goes")
    XCTAssertNil(defaults.object(forKey: MinimumBuild.triedKey))
  }

  func testTheCheckKeepsItsLastAnswerWhenAnAskFailsAndTakesARefusalsMinimumAtOnce() async {
    let answers = Answers()
    let check = MinimumBuildCheck(fetch: { try await answers.next() }, sleep: { _ in try await Task.sleep(for: .seconds(3600 * 24)) })
    var changes = 0
    check.changed = { changes += 1 }
    await answers.push(.failure(URLError(.notConnectedToInternet)))
    await check.refresh()
    XCTAssertNil(check.minBuild, "offline at launch: no minimum")
    XCTAssertEqual(changes, 0)
    await answers.push(.success(245))
    await check.refresh()
    XCTAssertEqual(check.minBuild, 245)
    await answers.push(.failure(URLError(.timedOut)))
    await check.refresh()
    XCTAssertEqual(check.minBuild, 245, "a failed ask keeps what this launch heard")
    await answers.push(.success(nil))
    await check.refresh()
    XCTAssertNil(check.minBuild, "unset on the server: none")

    // Started: a request refused for this build counts its minimum at once, then the server is asked, and has the last word.
    let asked = await answers.calls
    check.start()
    while await answers.calls == asked { await Task.yield() }  // the launch's ask (nothing queued: it fails)
    await answers.push(.success(260))
    NotificationCenter.default.post(name: DewMinimumBuildRefusal.notification, object: nil, userInfo: ["minBuild": 255])
    XCTAssertEqual(check.minBuild, 255)
    while check.minBuild != 260 { await Task.yield() }
    check.stop()
  }

  func testOfOverlappingAsksTheLatestAnswerCounts() async {
    let held = Held()
    let check = MinimumBuildCheck(fetch: { await held.answer() })
    let first = Task { await check.refresh() }
    while await held.waiting < 1 { await Task.yield() }
    let second = Task { await check.refresh() }
    while await held.waiting < 2 { await Task.yield() }
    await held.release(1, with: 300)
    await second.value
    await held.release(0, with: 200)  // the earlier ask comes back late
    await first.value
    XCTAssertEqual(check.minBuild, 300)
  }

  func testEveryRequestSaysWhichAppAndBuildSentIt() async throws {
    XCTAssertEqual(DewAPIClient.clientName(info: ["CFBundleVersion": "245", "SUFeedURL": "https://updates.example/beta/appcast.xml"]), "mac/245")
    XCTAssertEqual(DewAPIClient.clientName(info: ["CFBundleVersion": "245"]), "mac/dev", "no feed: a local build")
    // A fix link's test build and its way-back send their dotted build; the server reads the build each was made over.
    XCTAssertEqual(DewAPIClient.clientName(info: ["CFBundleVersion": "403.1", "SUFeedURL": "https://u.example/a.xml"]), "mac/403.1")
    XCTAssertEqual(DewAPIClient.clientName(info: ["CFBundleVersion": "403.1.1", "SUFeedURL": "https://u.example/a.xml"]), "mac/403.1.1")
    XCTAssertEqual(DewAPIClient.clientName(info: ["CFBundleVersion": "0", "SUFeedURL": "https://u.example/a.xml"]), "mac/dev")
    XCTAssertEqual(DewAPIClient.clientName(info: ["CFBundleVersion": "245", "SUFeedURL": "$(DEW_UPDATE_FEED_URL)"]), "mac/dev")
    XCTAssertEqual(DewAPIClient.clientName(info: nil), "mac/dev")

    let t = FakeDewTransport()
    t.set("GET", "/v1/me", .json(DewTestConfig.me()))
    t.set("GET", "/v1/app", .json(["minBuild": 245]))
    t.set("POST", "/v1/auth/email/start", .json(["sent": true], status: 202))
    let client = DewAPIClient(config: DewTestConfig.config, transport: t)
    _ = try await client.me(token: "t")
    try await client.startEmailSignIn(email: "a@b.com")
    let set = try await client.minimumBuild()
    XCTAssertEqual(set, 245)
    t.set("GET", "/v1/app", .json(["minBuild": NSNull()]))
    let unset = try await client.minimumBuild()
    XCTAssertNil(unset)
    XCTAssertEqual(t.requests("GET", "/v1/app").last?.value(forHTTPHeaderField: "Authorization"), nil, "public: no token")
    for request in t.requests {
      XCTAssertEqual(request.value(forHTTPHeaderField: "X-Dew-Client"), DewAPIClient.client, request.url?.path ?? "")
    }
  }

  func testA426AppUpdateRequiredSaysTheServersWordsAndIsNoted() async throws {
    let t = FakeDewTransport()
    t.set("GET", "/v1/me", .json(refused, status: 426, headers: ["X-Dew-Min-Build": "245"]))
    let client = DewAPIClient(config: DewTestConfig.config, transport: t)
    let noted = Noted()
    let observer = NotificationCenter.default.addObserver(forName: DewMinimumBuildRefusal.notification, object: nil, queue: nil) {
      noted.add($0.userInfo?["minBuild"] as? Int)
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    do {
      _ = try await client.me(token: "t")
      XCTFail("expected an error")
    } catch let error as DewAPIError {
      XCTAssertEqual(error, .appUpdateRequired(minBuild: 245, message: "This version of Dew is too old. Update Dew to keep using it."))
      XCTAssertEqual(error.errorDescription, "This version of Dew is too old. Update Dew to keep using it.")
      XCTAssertFalse(error.isUnauthorized, "never a sign-out")
      XCTAssertEqual(DewAccount.signInFailureMessage(error, code: true), "This version of Dew is too old. Update Dew to keep using it.",
                     "a sign-in says the server's words, never that the code was wrong")
    }
    XCTAssertEqual(noted.values, [245], "noted as the answer came")
    XCTAssertEqual(DewAPIError.appUpdateRequired(minBuild: nil, message: nil).errorDescription,
                   "This version of Dew is too old. Update Dew to keep using it.")
    // Another 426 (live sync's format) stays what it was, and isn't noted.
    XCTAssertEqual(DewAPIError.response(status: 426, data: Data(#"{"error":{"code":"update_required","message":"m"}}"#.utf8)),
                   .http(status: 426, message: "m"))
    t.set("GET", "/v1/sync/records", .json(["error": ["code": "update_required", "message": "m"]], status: 426))
    _ = try? await client.pullRecords(after: 0, token: "t")
    XCTAssertEqual(noted.values, [245])
  }

  func testLiveSyncDoesntTakeTheMinimumForTheAccountsFormat() async throws {
    let t = FakeDewTransport()
    let client = DewAPIClient(config: DewTestConfig.config, transport: t)
    t.set("GET", "/v1/sync/records", .json(refused, status: 426, headers: ["X-Dew-Min-Build": "245"]))
    do {
      _ = try await client.pullRecords(after: 0, token: "t")
      XCTFail("expected an error")
    } catch let error as DewAPIError {
      XCTAssertEqual(error, .appUpdateRequired(minBuild: 245, message: "This version of Dew is too old. Update Dew to keep using it."))
    }
    t.set("POST", "/v1/sync/records", .json(refused, status: 426))
    do {
      _ = try await client.pushRecords([], deviceID: "d", epoch: 1, after: 0, format: 1, token: "t")
      XCTFail("expected an error")
    } catch is LiveUpdateRequired {
      XCTFail("the minimum isn't a sync format: sync doesn't pause for it")
    } catch let error as DewAPIError {
      XCTAssertEqual(error, .appUpdateRequired(minBuild: 245, message: "This version of Dew is too old. Update Dew to keep using it."))
    }
    t.set("GET", "/v1/sync/records", .json(["error": ["code": "update_required", "message": "m"]], status: 426))
    do { _ = try await client.pullRecords(after: 0, token: "t"); XCTFail() } catch is LiveUpdateRequired {}
  }
}

/// Answers handed out in order, as the server would give them.
private actor Answers {
  private var queue: [Result<Int?, any Error>] = []
  private(set) var calls = 0
  func push(_ answer: Result<Int?, any Error>) { queue.append(answer) }
  func next() throws -> Int? {
    calls += 1
    guard !queue.isEmpty else { throw URLError(.cannotConnectToHost) }
    return try queue.removeFirst().get()
  }
}

/// Refusals as they were posted (from the request's thread).
private final class Noted: @unchecked Sendable {
  private let lock = NSLock()
  private var list: [Int?] = []
  var values: [Int?] { lock.withLock { list } }
  func add(_ value: Int?) { lock.withLock { list.append(value) } }
}

/// Asks held open until the test answers them, in any order.
private actor Held {
  private var continuations: [CheckedContinuation<Int?, Never>?] = []
  var waiting: Int { continuations.count }
  func answer() async -> Int? { await withCheckedContinuation { continuations.append($0) } }
  func release(_ index: Int, with value: Int?) {
    continuations[index]?.resume(returning: value)
    continuations[index] = nil
  }
}
