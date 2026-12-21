import CryptoKit
import os
import XCTest
@testable import DewCore

/// Encrypted sync's Approve on another Mac: the exchange's crypto
/// (`SyncJoin`), and Macs asking for and approving the account's key through live sync's `keyjoin` records on the fake
/// server (its copy of `mergeJoin`'s rules): Allow, Don't allow, a request that runs out, the first answer winning, a
/// server swapping keys, and the per-account switch.
@MainActor
final class LiveSyncKeyRequestTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!
  private let keysA = MemorySyncKeyStore()
  private let keysB = MemorySyncKeyStore()
  private let account = FakeLiveServer.accountID.uuidString

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = true }
    b.configureLive = { [keysB] live in live.keyStore = keysB }
  }

  private func rounds(_ macs: LiveMac..., n: Int = 3) async throws {
    for _ in 0..<n { for mac in macs { try await mac.round() } }
  }

  // MARK: The crypto

  func testBothSidesWorkOutTheSameDigitsAndTheKeyOpensOnlyForThatRequest() throws {
    let key = SyncKey.random(account: account)
    let asker = SyncJoin.Asker()
    let answerer = SyncJoin.Answerer()
    let askerDigits = try XCTUnwrap(asker.digits(answer: answerer.answer, account: account))
    let answererDigits = try XCTUnwrap(answerer.digits(commit: asker.commit, pub: asker.pub, nonce: asker.nonce, account: account))
    XCTAssertEqual(askerDigits, answererDigits)
    XCTAssertEqual(askerDigits.count, 6)
    XCTAssertTrue(askerDigits.allSatisfy(\.isNumber))
    let sealed = try XCTUnwrap(answerer.seal(key, commit: asker.commit, pub: asker.pub, nonce: asker.nonce, account: account, device: "mac-b"))
    XCTAssertEqual(asker.open(sealed, answer: answerer.answer, account: account, device: "mac-b", keyID: key.id), key)
    XCTAssertNil(asker.open(sealed, answer: answerer.answer, account: account, device: "mac-c", keyID: key.id), "for that device only")
    XCTAssertNil(asker.open(sealed, answer: answerer.answer, account: UUID().uuidString, device: "mac-b", keyID: key.id), "and account")
    XCTAssertNil(asker.open(sealed, answer: answerer.answer, account: account, device: "mac-b", keyID: SyncKey.random(account: account).id),
                 "and the key the account names")
    XCTAssertNil(SyncJoin.Asker().open(sealed, answer: answerer.answer, account: account, device: "mac-b", keyID: key.id), "another request's keys")
    XCTAssertNil(asker.open(sealed, answer: SyncJoin.Answerer().answer, account: account, device: "mac-b", keyID: key.id), "another answer")
  }

  func testARevealThatDoesntMatchItsCommitmentIsRefused() {
    let asker = SyncJoin.Asker()
    let other = SyncJoin.Asker()
    let answerer = SyncJoin.Answerer()
    XCTAssertNil(answerer.digits(commit: asker.commit, pub: other.pub, nonce: asker.nonce, account: account), "another key")
    XCTAssertNil(answerer.digits(commit: asker.commit, pub: asker.pub, nonce: other.nonce, account: account), "another nonce")
    XCTAssertNil(answerer.seal(SyncKey.random(account: account), commit: asker.commit, pub: other.pub, nonce: other.nonce, account: account,
                               device: "mac-b"), "nothing sealed to it")
  }

  /// A server in the middle gives each side its own key: the new device sees the server's answer, the old Mac the
  /// server's request. The digits differ (but for one time in a million), so the person doesn't press Allow.
  func testAServerSwappingKeysGetsDifferentDigits() throws {
    var same = 0
    for _ in 0..<200 {
      let asker = SyncJoin.Asker(), answerer = SyncJoin.Answerer()
      let fakeAsker = SyncJoin.Asker(), fakeAnswerer = SyncJoin.Answerer()
      let onNew = try XCTUnwrap(asker.digits(answer: fakeAnswerer.answer, account: account))
      let onOld = try XCTUnwrap(answerer.digits(commit: fakeAsker.commit, pub: fakeAsker.pub, nonce: fakeAsker.nonce, account: account))
      if onNew == onOld { same += 1 }
      // And a seal from the real Mac to the server's key doesn't open on the new device.
      let sealed = try XCTUnwrap(answerer.seal(SyncKey.random(account: account), commit: fakeAsker.commit, pub: fakeAsker.pub,
                                               nonce: fakeAsker.nonce, account: account, device: "mac-b"))
      XCTAssertNil(asker.open(sealed, answer: answerer.answer, account: account, device: "mac-b", keyID: SyncKey.random(account: account).id))
    }
    XCTAssertEqual(same, 0)
  }

  /// The iOS app salts keys with the same account string as the Mac (`SyncService.accountUUID`), from the Dew user id.
  func testTheAccountStringIsTheMacsForAnyUserID() {
    for id in ["jd7abc123convexid", FakeLiveServer.accountID.uuidString, FakeLiveServer.accountID.uuidString.lowercased()] {
      XCTAssertEqual(SyncKey.account(userID: id), SyncService.accountUUID(id).uuidString, id)
    }
  }

  /// Which request a Mac's card shows: one still to answer before one shown elsewhere, never one the person closed, so
  /// closing the first device's card shows the second's; a request, not a device: the same device asking again (a
  /// relaunch) shows, its old card's ✕ notwithstanding.
  func testTheShownRequestSkipsClosedOnesAndAnswersElsewhere() {
    typealias A = LiveKeyRequests.Approval
    let first = A(id: "mac-1", commit: "c1", name: "MacBook Air", stage: .asking)
    let firstAgain = A(id: "mac-1", commit: "c1b", name: "MacBook Air", stage: .asking)
    let second = A(id: "mac-2", commit: "c2", name: "MacBook Pro", stage: .digits("123456"))
    let elsewhere = A(id: "mac-3", commit: "c3", name: "iMac", stage: .elsewhere("Mac mini"))
    let rows: [(approvals: [A], closed: Set<String>, shown: String?, why: String)] = [
      ([first, second], [], "mac-1.c1", "the first"),
      ([first, second], ["mac-1.c1"], "mac-2.c2", "the first closed: the second"),
      ([first, second], ["mac-1.c1", "mac-2.c2"], nil, "both closed: none"),
      ([elsewhere, second], [], "mac-2.c2", "one to answer before one shown elsewhere"),
      ([elsewhere, second], ["mac-2.c2"], "mac-3.c3", "that one closed: the one shown elsewhere"),
      ([firstAgain], ["mac-1.c1"], "mac-1.c1b", "the same device asking again: its new request shows"),
      ([], [], nil, "none asking"),
    ]
    for row in rows {
      let shown = LiveKeyRequests.shown(row.approvals) { row.closed.contains("\($0.id).\($0.commit)") }
      XCTAssertEqual(shown.map { "\($0.id).\($0.commit)" }, row.shown, row.why)
    }
  }

  func testTheDigitsShowAsTwoGroupsOfThreeAndKeepTheirZeros() {
    XCTAssertEqual(SyncJoin.display("482913"), "482 913")
    XCTAssertEqual(SyncJoin.digits(nonce: Data(count: 32), pubNew: Data(count: 32), answer: Data(count: 32), account: "x").count, 6)
    let counts = (0..<300).map { _ in SyncJoin.digits(nonce: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }, pubNew: Data(), answer: Data(),
                                                      account: "x") }
    XCTAssertTrue(counts.allSatisfy { $0.count == 6 })
    XCTAssertFalse(SyncJoin.modelName.isEmpty)
    XCTAssertFalse(SyncJoin.modelName.contains("'s"), "a model, not the computer's name")
  }

  // MARK: Two Macs

  /// A seals; B finds the account sealed and asks by itself; A shows the card but answers only on Show numbers; both
  /// show the same digits; Allow on A; B has the key and A's sealed records; the request goes.
  func testAMacWithoutTheKeyAsksAndAnotherMacsAllowGivesItTheKey() async throws {
    let w = Fixture.workspace("Bank stuff", in: a.library)
    Fixture.tab("https://bank.example/login", title: "Bank", in: w)
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b, n: 1)
    XCTAssertTrue(b.live.needsHistoryKey)
    XCTAssertEqual(b.live.keyRequests.ask, .waiting(digits: nil), "B asked by itself")
    XCTAssertTrue(b.live.waitsForKey, "and waits for the key")
    let request = try XCTUnwrap(server.row(SyncJoin.collection, "mac-b"))
    XCTAssertEqual(request.fields["name"] as? String, SyncJoin.modelName, "named by its model")
    XCTAssertNotNil(request.fields["commit"] as? String)
    XCTAssertNil(request.fields["pub"], "its key isn't revealed before an answer")

    try await rounds(a, n: 2)
    XCTAssertEqual(a.live.keyRequests.approvals.map(\.stage), [.asking], "A shows the card")
    XCTAssertNil(server.row(SyncJoin.collection, "mac-b")?.fields["answer"], "and doesn't answer by itself")
    await a.live.showKeyRequestNumbers("mac-b")
    XCTAssertEqual(server.row(SyncJoin.collection, "mac-b")?.fields["by"] as? String, "mac-a", "A answered on Show numbers")
    XCTAssertEqual(a.live.keyRequests.approvals.map(\.stage), [.checking], "no digits before B's reveal")
    try await rounds(b, n: 1)
    guard case .waiting(let onB?) = b.live.keyRequests.ask else { return XCTFail("B shows digits: \(b.live.keyRequests.ask)") }
    try await rounds(a, n: 1)
    let card = try XCTUnwrap(a.live.keyRequests.approvals.first)
    XCTAssertEqual(card.digits, onB, "both show the same digits")
    XCTAssertEqual(card.name, SyncJoin.modelName)
    XCTAssertNil(card.answeredOn)

    await a.live.allowKeyRequest("mac-b")
    XCTAssertTrue(a.live.keyRequests.approvals.isEmpty, "the card goes")
    XCTAssertNotNil(server.row(SyncJoin.collection, "mac-b")?.fields["sealed"])
    try await rounds(b)
    XCTAssertFalse(b.live.needsHistoryKey)
    XCTAssertEqual(try keysB.load(account: account), try keysA.load(account: account), "B keeps the account's key")
    XCTAssertEqual(b.live.keyRequests.ask, .none)
    XCTAssertEqual(b.workspace("Bank stuff")?.tabs.first?.url?.absoluteString, "https://bank.example/login", "A's workspace on B")
    XCTAssertEqual(server.row(SyncJoin.collection, "mac-b")?.deletedAt != nil, true, "the request went")
    try await rounds(a, n: 1)
    XCTAssertTrue(a.live.keyRequests.approvals.isEmpty)
  }

  /// A new Mac waiting for the key listens on the doorbell: the other Mac's answer and its Allow reach it as they're
  /// sent, with no poll (it polls only every 30 seconds, so each step of the exchange waited up to that long).
  func testANewMacWaitingForTheKeyHearsTheOtherMacOnTheDoorbell() async throws {
    let bells = FakeDoorbells()
    ConvexDoorbell.factoryForTests = bells
    defer { ConvexDoorbell.factoryForTests = nil }
    server.rings = true
    b.configureLive = { [keysB] live in live.keyStore = keysB; live.usesDoorbell = true }
    let w = Fixture.workspace("Bank stuff", in: a.library)
    Fixture.tab("https://bank.example/login", title: "Bank", in: w)
    try await a.start()
    try await rounds(a)
    try await b.start()
    XCTAssertTrue(b.live.needsHistoryKey)
    XCTAssertEqual(b.live.keyRequests.ask, .waiting(digits: nil), "B asked by itself")
    XCTAssertEqual(bells.listening, 1, "B listens while it waits for the key")

    try await rounds(a, n: 1)
    await a.live.showKeyRequestNumbers("mac-b")
    try await heard(b, bells)
    XCTAssertNotNil(server.row(SyncJoin.collection, "mac-b")?.fields["pub"], "B saw the answer and revealed its key")
    guard case .waiting(let onB?) = b.live.keyRequests.ask else { return XCTFail("B shows digits: \(b.live.keyRequests.ask)") }
    try await rounds(a, n: 1)
    XCTAssertEqual(a.live.keyRequests.approvals.first?.digits, onB)

    await a.live.allowKeyRequest("mac-b")
    try await heard(b, bells)
    XCTAssertFalse(b.live.needsHistoryKey, "B took the key as it came")
    XCTAssertEqual(b.workspace("Bank stuff")?.tabs.first?.url?.absoluteString, "https://bank.example/login", "A's workspace on B")
  }

  /// The doorbell rings, as after another Mac's push: `mac` syncs by itself, and the test waits for that sync to end.
  private func heard(_ mac: LiveMac, _ bells: FakeDoorbells) async throws {
    bells.ring(server)
    for _ in 0..<100 where !mac.live.isSyncing { await Task.yield() }
    try await mac.settle()
    await mac.session.waitForWrites()
  }

  // MARK: One device's requests, on their own

  /// Another device's request bounces the Dock icon once, only when nothing else reaches the person: Dew in the
  /// background, no notification allowed, the request still open.
  func testTheDockBouncesOnlyWhenNothingElseReachesThePerson() {
    XCTAssertTrue(LiveKeyRequests.bouncesDock(inFront: false, notifies: false, stillOpen: true, alreadyBounced: false))
    XCTAssertFalse(LiveKeyRequests.bouncesDock(inFront: true, notifies: false, stillOpen: true, alreadyBounced: false), "its card shows")
    XCTAssertFalse(LiveKeyRequests.bouncesDock(inFront: false, notifies: true, stillOpen: true, alreadyBounced: false), "the notification shows")
    XCTAssertFalse(LiveKeyRequests.bouncesDock(inFront: false, notifies: false, stillOpen: false, alreadyBounced: false), "answered or gone")
    XCTAssertFalse(LiveKeyRequests.bouncesDock(inFront: false, notifies: false, stillOpen: true, alreadyBounced: true), "once a request")
  }

  /// A request is notified once, and the same device asking again (Ask again, or after a relaunch) is a new request that
  /// is notified too; 3 an hour across every request.
  func testEachRequestIsNotifiedOnceEvenFromTheSameDevice() {
    var notifications = LiveKeyRequests.Notifications()
    let at = Date(timeIntervalSince1970: 1_793_000_000)
    func request(_ id: String, _ commit: String) -> LiveKeyRequests.Approval {
      LiveKeyRequests.Approval(id: id, commit: commit, name: "iPhone", stage: .asking)
    }
    XCTAssertTrue(notifications.mayPost(request("device-1", "c1"), now: at))
    XCTAssertFalse(notifications.mayPost(request("device-1", "c1"), now: at), "once a request")
    XCTAssertTrue(notifications.mayPost(request("device-1", "c2"), now: at), "the device asked again")
    XCTAssertTrue(notifications.mayPost(request("mac-x", "c3"), now: at))
    XCTAssertFalse(notifications.mayPost(request("mac-y", "c4"), now: at), "3 an hour")
    XCTAssertTrue(notifications.mayPost(request("mac-y", "c4"), now: at + 3601), "an hour on")
  }

  /// A request A pulled before it quit shows again after the relaunch (A's cursor is past it: the server doesn't send it
  /// again), and Show numbers answers it. A delete that comes down ends it, and one whose 15 minutes ran out while A was
  /// closed doesn't come back.
  func testARequestPulledBeforeARelaunchStillShows() async throws {
    server.serverNow = a.clock * 1000
    try await a.start()
    try await rounds(a)
    server.plantJoin("mac-x")
    server.plantJoin("mac-y")
    try await rounds(a, n: 1)
    XCTAssertEqual(a.live.keyRequests.approvals.map(\.id), ["mac-x", "mac-y"])
    try await a.relaunch()
    try await rounds(a, n: 1)
    XCTAssertEqual(a.live.keyRequests.approvals.map(\.stage), [.asking, .asking], "both cards are back")
    await a.live.showKeyRequestNumbers("mac-x")
    XCTAssertEqual(server.row(SyncJoin.collection, "mac-x")?.fields["by"] as? String, "mac-a", "Show numbers answers")
    server.expireJoin("mac-y")
    try await rounds(a, n: 1)
    XCTAssertEqual(a.live.keyRequests.approvals.map(\.id), ["mac-x"], "the delete ended mac-y's card")

    server.plantJoin("mac-z")
    server.plantJoin("mac-w")
    try await rounds(a, n: 1)
    XCTAssertTrue(a.live.keyRequests.approvals.contains { $0.id == "mac-z" })
    // Don't allow before Show numbers sends nothing: the row stays on the server, but the card is done here.
    await a.live.refuseKeyRequest("mac-z")
    try await a.relaunch()
    try await rounds(a, n: 1)
    XCTAssertFalse(a.live.keyRequests.approvals.contains { $0.id == "mac-z" }, "turned down: it doesn't come back")
    XCTAssertTrue(a.live.keyRequests.approvals.contains { $0.id == "mac-w" })
    a.clock += SyncJoin.lifetime + 120
    try await a.relaunch()
    try await rounds(a, n: 1)
    XCTAssertFalse(a.live.keyRequests.approvals.contains { $0.id == "mac-w" }, "ran out while A was closed")
  }

  /// Past the hour's 5 requests the page offers no Ask; once the hour has gone by it does again.
  func testTooManyRequestsOffersAskAgainOnceTheHourHasGone() {
    var now = Date(timeIntervalSince1970: 1_793_000_000)
    let requests = LiveKeyRequests(device: "mac-b")
    requests.now = { now }
    for _ in 0..<LiveKeyRequests.asksAnHour { requests.startAsking() }
    XCTAssertFalse(requests.startAsking())
    XCTAssertEqual(requests.ask, .limited)
    now += 3_601
    requests.tick(account: account, key: nil)
    XCTAssertEqual(requests.ask, .notAsked, "Ask is offered again")

    // The server's own limit (the account's, which other devices use up too): this device's count says nothing about
    // it, so its hour runs from the refusal.
    requests.startAsking(byItself: true)
    requests.sent([], rejected: [.init(collection: SyncJoin.collection, id: "mac-b", reason: "limited")])
    XCTAssertEqual(requests.ask, .limited)
    now += 60
    requests.tick(account: account, key: nil)
    XCTAssertEqual(requests.ask, .limited, "not offered again a minute on")
    XCTAssertFalse(requests.startAsking())
    // A relaunch's own ask (it asked by itself this hour already): too many, not an Ask that can only be refused.
    XCTAssertFalse(requests.startAsking(byItself: true))
    XCTAssertEqual(requests.ask, .limited)
    now += 3_601
    requests.tick(account: account, key: nil)
    XCTAssertEqual(requests.ask, .notAsked, "an hour after the refusal")
  }

  /// The key came another way (iCloud Keychain, the code) before the request went up: it never goes.
  func testARequestNotSentYetDoesntGoOnceTheKeyCame() {
    let requests = LiveKeyRequests(device: "mac-b")
    requests.startAsking()
    requests.stopAsking()
    XCTAssertFalse(requests.outbox.contains { $0.create == true }, "\(requests.outbox)")
  }

  /// Ask again while the last request's delete is on its way: that delete coming down doesn't end the new request.
  func testTheLastRequestsDeleteDoesntEndTheNextOne() {
    let requests = LiveKeyRequests(device: "mac-b")
    requests.startAsking()
    requests.sent(requests.outbox, rejected: [])
    requests.stopAsking()
    requests.startAsking()
    let gone = LiveRow(collection: SyncJoin.collection, id: "mac-b", seq: 3, device: "mac-b", deleted: true, deletedAt: 1)
    _ = requests.take([gone], account: account, key: nil, keyID: "k")
    XCTAssertEqual(requests.ask, .waiting(digits: nil), "still asking")
    XCTAssertTrue(requests.outbox.contains { $0.create == true }, "and the new request still goes")
  }

  /// A answers (Show numbers) and both show the digits, then A relaunches: its one-off key is gone, so it can't
  /// Allow. The request goes, and B says nobody answered (with Ask again) instead of showing digits nobody can allow for
  /// the rest of the 15 minutes.
  func testAnAnswerAMacLostInARelaunchEndsTheRequest() async throws {
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await toDigits()
    XCTAssertNotNil(a.live.keyRequests.approvals.first?.digits)
    try await a.relaunch()
    try await rounds(a, n: 2)
    XCTAssertTrue(a.live.keyRequests.approvals.isEmpty, "no card about itself on A")
    XCTAssertNotNil(server.row(SyncJoin.collection, "mac-b")?.deletedAt, "the request went")
    try await rounds(b, n: 1)
    XCTAssertEqual(b.live.keyRequests.ask, .unanswered, "B can ask again")
  }

  /// B asked; A shows the numbers; B reveals; A has the digits.
  private func toDigits() async throws {
    try await rounds(b, a, n: 1)
    await a.live.showKeyRequestNumbers("mac-b")
    try await rounds(b, a, n: 1)
  }

  func testDontAllowEndsTheRequestAndAskAgainMakesANewOne() async throws {
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await toDigits()
    XCTAssertNotNil(a.live.keyRequests.approvals.first?.digits)
    await a.live.refuseKeyRequest("mac-b")
    XCTAssertTrue(a.live.keyRequests.approvals.isEmpty)
    try await rounds(b, n: 1)
    XCTAssertEqual(b.live.keyRequests.ask, .refused)
    XCTAssertTrue(b.live.needsHistoryKey)
    try await rounds(b, a, n: 1)
    XCTAssertEqual(b.live.keyRequests.ask, .refused, "not asked again by itself")
    XCTAssertTrue(a.live.keyRequests.approvals.isEmpty, "and gone from A")

    await b.live.askAgainForKey()
    XCTAssertEqual(b.live.keyRequests.ask, .waiting(digits: nil))
    try await toDigits()
    XCTAssertNotNil(a.live.keyRequests.approvals.first?.digits, "a new card on A")
  }

  /// Don't allow before Show numbers: the card goes here, nothing is answered, and the request runs out.
  func testDontAllowBeforeTheNumbersAnswersNothing() async throws {
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b, a, n: 1)
    await a.live.refuseKeyRequest("mac-b")
    try await rounds(a, n: 1)
    XCTAssertTrue(a.live.keyRequests.approvals.isEmpty)
    XCTAssertNil(server.row(SyncJoin.collection, "mac-b")?.fields["answer"])
  }

  func testARequestThatRunsOutSaysNobodyAnsweredAndItsCardGoes() async throws {
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b, a, n: 1)
    XCTAssertEqual(a.live.keyRequests.approvals.count, 1)
    server.expireJoin("mac-b")
    try await rounds(b, a, n: 1)
    XCTAssertEqual(b.live.keyRequests.ask, .unanswered)
    XCTAssertTrue(a.live.keyRequests.approvals.isEmpty)
  }

  /// Offline, the card still goes once the request's 15 minutes are past (by this Mac's clock).
  func testARequestsCardRunsOutOnAMacThatIsOffline() async throws {
    // The server stamps the request (`opened`) on A's clock, so A's 15 minutes are the request's.
    server.serverNow = a.clock * 1000
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b, a, n: 1)
    XCTAssertEqual(a.live.keyRequests.approvals.count, 1)
    server.offline = true
    a.clock += SyncJoin.lifetime + 120
    try? await a.round()
    XCTAssertTrue(a.live.keyRequests.approvals.isEmpty)
  }

  /// 5 requests an hour, counted on the Mac (the server's own limit doesn't count against a server that cheats).
  func testMoreThanFiveRequestsAnHourAreRefused() async throws {
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b, n: 1)
    for _ in 0..<5 { await b.live.askAgainForKey() }
    XCTAssertEqual(b.live.keyRequests.ask, .limited)
    b.clock += 3601
    server.serverNow = Date().timeIntervalSince1970 * 1000 + 3_601_000
    await b.live.askAgainForKey()
    XCTAssertEqual(b.live.keyRequests.ask, .waiting(digits: nil), "an hour on, it asks again")
  }

  /// A server that swaps the answer's key after B revealed its own (to grind digits that match A's): B takes the first
  /// answer only, and ends the request.
  func testAnAnswerThatChangesAfterTheRevealEndsTheRequest() async throws {
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b, a, n: 1)
    await a.live.showKeyRequestNumbers("mac-b")
    try await rounds(b, n: 1)
    guard case .waiting(_?) = b.live.keyRequests.ask else { return XCTFail("\(b.live.keyRequests.ask)") }
    server.tamper(SyncJoin.collection, "mac-b", "answer", SyncJoin.Answerer().answer)
    try await rounds(b, n: 1)
    XCTAssertEqual(b.live.keyRequests.ask, .failed)
    XCTAssertTrue(b.live.needsHistoryKey)
  }

  /// A reveal swapped by the server (a key that isn't the committed one) is refused on the answering Mac, never shown.
  func testARevealThatDoesntMatchIsRefusedOnTheAnsweringMac() async throws {
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b, a, n: 1)
    await a.live.showKeyRequestNumbers("mac-b")
    try await rounds(b, n: 1)
    server.tamper(SyncJoin.collection, "mac-b", "pub", SyncJoin.Asker().pub)
    try await rounds(a, n: 1)
    XCTAssertTrue(a.live.keyRequests.approvals.isEmpty)
    XCTAssertNotNil(server.row(SyncJoin.collection, "mac-b")?.fields["refused"])
  }

  // MARK: A server that tries to work through the digits

  /// The server makes the same request again and again with new commitments, to collect fresh one-off keys from A: A
  /// never answers by itself.
  func testRecommitsOnOneRequestGetNoAnswerWithoutAClick() async throws {
    try await a.start()
    try await rounds(a)
    server.plantJoin("mac-x")
    for _ in 0..<20 {
      server.tamper(SyncJoin.collection, "mac-x", "commit", SyncJoin.Asker().commit)
      try await a.round()
    }
    XCTAssertNil(server.row(SyncJoin.collection, "mac-x")?.fields["answer"], "no answer")
    XCTAssertEqual(a.live.keyRequests.approvals.map(\.stage), [.asking], "one card, waiting for the person")
  }

  /// Or many requests at once, under many ids: none is answered, and every card waits for the person.
  func testManyRequestsAtOnceGetNoAnswerWithoutAClick() async throws {
    try await a.start()
    try await rounds(a)
    for i in 0..<30 { server.plantJoin("mac-x\(i)") }
    try await rounds(a, n: 2)
    XCTAssertTrue((0..<30).allSatisfy { server.row(SyncJoin.collection, "mac-x\($0)")?.fields["answer"] == nil }, "no answer")
    XCTAssertEqual(a.live.keyRequests.approvals.count, 30)
    XCTAssertTrue(a.live.keyRequests.approvals.allSatisfy { $0.stage == .asking })
  }

  /// Even with the person clicking: 5 answers an hour across every request, counted across launches.
  func testAtMostFiveAnswersAnHourEvenAfterARelaunch() async throws {
    try await a.start()
    try await rounds(a)
    for i in 0..<5 { server.plantJoin("mac-x\(i)") }
    try await rounds(a, n: 1)
    for i in 0..<5 { await a.live.showKeyRequestNumbers("mac-x\(i)") }
    XCTAssertEqual((0..<5).filter { server.row(SyncJoin.collection, "mac-x\($0)")?.fields["by"] as? String == "mac-a" }.count, 5)
    server.plantJoin("mac-y")
    try await a.relaunch()
    try await rounds(a, n: 1)
    XCTAssertEqual(a.live.keyRequests.approvals.first { $0.id == "mac-y" }?.stage, .tooMany, "no more numbers this hour")
    await a.live.showKeyRequestNumbers("mac-y")
    XCTAssertNil(server.row(SyncJoin.collection, "mac-y")?.fields["answer"], "and no answer")
    a.clock += 3601
    try await rounds(a, n: 1)
    await a.live.showKeyRequestNumbers("mac-y")
    XCTAssertEqual(server.row(SyncJoin.collection, "mac-y")?.fields["by"] as? String, "mac-a", "an hour on, it answers")
  }

  /// The other way round: a Mac without the key asks by itself at most once an hour, even when a new epoch or a relaunch
  /// starts its requests over; then it waits for Ask.
  func testANewMacAsksByItselfAtMostOnceAnHour() async throws {
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await rounds(b, n: 1)
    let first = try XCTUnwrap(server.row(SyncJoin.collection, "mac-b")?.fields["commit"] as? String)
    b.live.keyRequests.reset()
    try await rounds(b, n: 2)
    XCTAssertEqual(b.live.keyRequests.ask, .notAsked, "it waits for Ask")
    try await b.relaunch()
    try await rounds(b, n: 2)
    XCTAssertEqual(b.live.keyRequests.ask, .notAsked, "after a relaunch too")
    // No new request by itself, and the one it made can't finish any more (its one-off keys went): it goes, so the
    // other Macs don't show a card whose Show numbers would wait on it for the rest of its 15 minutes.
    XCTAssertNotNil(server.row(SyncJoin.collection, "mac-b")?.deletedAt, "the request it can't finish went")
    try await rounds(a, n: 1)
    XCTAssertTrue(a.live.keyRequests.approvals.isEmpty, "and A's card with it")
    await b.live.askAgainForKey()
    XCTAssertNotEqual(server.row(SyncJoin.collection, "mac-b")?.fields["commit"] as? String, first, "Ask makes one")
  }

  /// Sync turned off on a Mac waiting for the key (setup's Skip for now): its request goes with it, so the other Mac's card
  /// goes at once rather than at the end of its 15 minutes. Turned back on within the hour, it asks again by itself; at
  /// once, before that delete has gone up, its new request waits for it (landing first, the delete would take it back).
  func testTurningSyncOffWhileWaitingTakesTheRequestBackAndOnAgainAsksAgain() async throws {
    try await a.start()
    try await rounds(a)
    try await b.start()
    try await toDigits()
    XCTAssertNotNil(a.live.keyRequests.approvals.first?.digits)
    let first = try XCTUnwrap(server.row(SyncJoin.collection, "mac-b")?.fields["commit"] as? String)
    b.sync.setAutoSync([.cookies], showNotification: false)
    XCTAssertFalse(b.live.isActive)
    await b.live.withdrawal?.value
    XCTAssertNotNil(server.row(SyncJoin.collection, "mac-b")?.deletedAt, "the request went")
    try await rounds(a, n: 1)
    XCTAssertTrue(a.live.keyRequests.approvals.isEmpty, "A's card with it")

    b.sync.setAutoSync([.session, .cookies], showNotification: false)
    try await b.settle()
    try await rounds(b, n: 1)
    XCTAssertEqual(b.live.keyRequests.ask, .waiting(digits: nil), "B asked again by itself")
    let again = try XCTUnwrap(server.row(SyncJoin.collection, "mac-b"))
    XCTAssertNil(again.deletedAt)
    XCTAssertNotEqual(again.fields["commit"] as? String, first, "a new request")
    try await rounds(a, n: 1)
    XCTAssertEqual(a.live.keyRequests.approvals.map(\.stage), [.asking], "A shows its card again")

    // Off and on again at once, the delete still on its way: the new request goes up after it, and stays.
    let held = Gate()
    let requests = Requests()
    server.beforePushChanges = { device, changes in
      guard device == "mac-b" else { return }
      let mine = changes.filter { $0["collection"] as? String == SyncJoin.collection && $0["id"] as? String == "mac-b" }
      if mine.contains(where: { $0["delete"] != nil }) { await held.wait() }
      if mine.contains(where: { $0["set"] != nil }) { await requests.note(whileHeld: !(await held.isOpen)); await held.open() }
    }
    // The delete goes on once B's sync waits for it, or once B's new request comes without waiting.
    b.live.waitingForWithdrawal = { Task { await held.open() } }
    b.sync.setAutoSync([.cookies], showNotification: false)
    b.sync.setAutoSync([.session, .cookies], showNotification: false)
    await held.wait()
    await b.live.withdrawal?.value
    b.live.waitingForWithdrawal = nil
    try await b.settle()
    try await rounds(b, n: 1)
    server.beforePushChanges = nil
    let whileHeld = await requests.whileHeld
    XCTAssertFalse(whileHeld, "the new request waited for the delete")
    XCTAssertNil(server.row(SyncJoin.collection, "mac-b")?.deletedAt, "and stays")
    XCTAssertEqual(b.live.keyRequests.ask, .waiting(digits: nil))
  }

  /// Holds the fake server's push of a request's delete until opened.
  private actor Gate {
    private(set) var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
    func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
  }

  /// Whether a Mac's new request went while its delete was held.
  private actor Requests {
    private(set) var whileHeld = false
    func note(whileHeld held: Bool) { if held { whileHeld = true } }
  }

  /// Three Macs: A and C both have the key; the first answer wins; the other shows "… is showing the numbers".
  func testTheFirstMacToAnswerIsTheOneAndTheOtherSaysWhere() async throws {
    let keysC = MemorySyncKeyStore()
    let c = await LiveMac("mac-c", server: server)
    c.configureLive = { [keysC] live in live.keyStore = keysC }
    try await a.start()
    try await rounds(a)
    try keysC.save(XCTUnwrap(keysA.load(account: account)), account: account)
    try await c.start()
    try await rounds(c)
    XCTAssertFalse(c.live.needsHistoryKey)
    try await b.start()
    try await rounds(b, a, c, n: 1)
    XCTAssertEqual(a.live.keyRequests.approvals.map(\.stage), [.asking])
    XCTAssertEqual(c.live.keyRequests.approvals.map(\.stage), [.asking])
    await a.live.showKeyRequestNumbers("mac-b")
    try await rounds(b, a, c, n: 1)
    XCTAssertEqual(server.row(SyncJoin.collection, "mac-b")?.fields["by"] as? String, "mac-a")
    XCTAssertNotNil(a.live.keyRequests.approvals.first?.digits)
    let onC = try XCTUnwrap(c.live.keyRequests.approvals.first)
    XCTAssertNil(onC.digits)
    XCTAssertEqual(onC.answeredOn, SyncJoin.modelName, "C's card says to answer on A")
    await c.live.allowKeyRequest("mac-b")
    XCTAssertNil(server.row(SyncJoin.collection, "mac-b")?.fields["sealed"], "C can't allow it")
    await a.live.allowKeyRequest("mac-b")
    try await rounds(b, c, n: 2)
    XCTAssertFalse(b.live.needsHistoryKey)
    XCTAssertTrue(c.live.keyRequests.approvals.isEmpty)
  }

  func testTheRecoveryCodeEndsAnOpenRequest() async throws {
    try await a.start()
    try await rounds(a)
    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)
    try await b.start()
    try await rounds(b, n: 1)
    XCTAssertEqual(b.live.keyRequests.ask, .waiting(digits: nil))
    let done = await b.live.useRecoveryCode(code.display)
    XCTAssertEqual(done, .done)
    try await rounds(b, n: 1)
    XCTAssertEqual(b.live.keyRequests.ask, .none)
    XCTAssertEqual(server.row(SyncJoin.collection, "mac-b")?.deletedAt != nil, true)
  }

  /// The key comes (here the code; iCloud Keychain's copy does the same) while this Mac's join waits on
  /// its question (Combine, Use the account's). The request's delete still goes up, so the other Macs' cards go.
  func testTheRequestEndsWhileTheJoinStillWaitsOnItsQuestion() async throws {
    Fixture.workspace("A's", in: a.library)
    try await a.start()
    try await rounds(a)
    let code = RecoveryCode.generate()
    _ = await a.live.keepRecoveryCode(code)
    try await rounds(a, n: 1)
    let asked = JoinAsks()
    b.configureLive = { [keysB] live in
      live.keyStore = keysB
      live.asksJoin = { asked.questions.append($0) }
    }
    Fixture.workspace("B's own", in: b.library)
    try await b.start()
    try await rounds(b, n: 1)
    XCTAssertNotNil(server.row(SyncJoin.collection, "mac-b").flatMap { $0.deletedAt == nil ? $0 : nil }, "B asked")
    let done = await b.live.useRecoveryCode(code.display)
    XCTAssertEqual(done, .done)
    try await rounds(b)
    XCTAssertNotNil(asked.questions.compactMap { $0 }.last, "the join asks its question")
    XCTAssertTrue(b.live.state.joining, "and waits on it")
    XCTAssertEqual(server.row(SyncJoin.collection, "mac-b")?.deletedAt != nil, true, "B's request went all the same")
    try await rounds(a, n: 1)
    XCTAssertTrue(a.live.keyRequests.approvals.isEmpty, "so A's card went")
  }

  /// A Mac without the key never answers (it couldn't seal one).
  func testOnlyAMacWithTheKeyAnswers() async throws {
    try await a.start()
    try await rounds(a)
    let c = await LiveMac("mac-c", server: server)
    c.configureLive = { live in live.keyStore = MemorySyncKeyStore() }
    try await c.start()
    try await b.start()
    try await rounds(b, c, n: 2)
    XCTAssertTrue(c.live.keyRequests.approvals.isEmpty)
    XCTAssertNil(server.row(SyncJoin.collection, "mac-b")?.fields["answer"])
  }

  /// A join request made while the migration still has hundreds of records to send goes in a push of 500 with them.
  /// Before, the push had 501, the server refused it whole, and every sync after failed the same way.
  func testAJoinRequestMadeMidMigrationKeepsThePushWithin500() async throws {
    let cap = 25
    a.live.maxChangesPerPush = cap
    server.maxChangesPerPush = cap
    let w = Fixture.workspace("Many", in: a.library)
    for i in 0..<60 { Fixture.tab("https://many.example/\(i)", title: "Page \(i)", in: w) }
    nonisolated(unsafe) let requests = a.live.keyRequests
    let once = OSAllocatedUnfairLock(initialState: false)
    server.beforePushChanges = { _, changes in
      guard changes.filter({ $0["collection"] as? String == LiveSyncRecords.page }).count >= 20,
            once.withLock({ (done: inout Bool) -> Bool in defer { done = true }; return !done }) else { return }
      await MainActor.run { _ = requests.startAsking() }
    }
    try await a.start()
    try await rounds(a, n: 6)
    XCTAssertLessThanOrEqual(server.mostChangesPushed, cap, "no push over the server's push limit")
    XCTAssertNil(a.live.lastError)
    XCTAssertNotNil(server.row(SyncJoin.collection, "mac-a")?.fields["commit"], "the request went up")
    let pages = server.rows(LiveSyncRecords.page).filter { $0.deletedAt == nil }
    XCTAssertEqual(pages.count, 60, "and every page")
  }

  // MARK: The switch

  /// With the server's switch on for the account, the first Mac makes the key with `sealsHistory` off; without it, none.
  func testTheServersSwitchMakesTheKey() async throws {
    // setUp's configuration seals here; this Mac doesn't.
    a.configureLive = { [keysA] live in live.keyStore = keysA; live.sealsHistory = false }
    try await a.start()
    try await rounds(a)
    XCTAssertNil(try keysA.load(account: account), "off: no key")
    XCTAssertNil(server.row(LiveSyncRecords.syncKey, "account"))
    server.sealsAccount = true
    try await rounds(a)
    XCTAssertTrue(a.live.serverSeals)
    let key = try XCTUnwrap(keysA.load(account: account), "on: the key")
    XCTAssertEqual(server.row(LiveSyncRecords.syncKey, "account")?.fields["keyId"] as? String, key.id, "the account sealed with it")
  }
}
