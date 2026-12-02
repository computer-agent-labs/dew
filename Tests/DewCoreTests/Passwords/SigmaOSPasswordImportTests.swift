import XCTest
@testable import DewCore

final class SigmaOSPasswordImportTests: XCTestCase {
  private func payload(_ json: String) -> Data { Data(json.utf8) }

  func testHelperReplyBecomesImportRows() throws {
    let rows = try SigmaOSPasswordImport.rows(fromHelperPayload: payload("""
      {"logins":[
        {"host":"github.com","username":"octocat","password":"pw"},
        {"host":" linear.app ","username":"me","password":"s3cret"},
        {"host":"","username":"nohost","password":"pw"},
        {"host":"example.com","username":"nopass","password":""}
      ]}
      """))
    XCTAssertEqual(rows.map(\.host), ["github.com", "linear.app"], "a login with no host or no password is dropped; the host is trimmed")
    XCTAssertEqual(rows.map(\.username), ["octocat", "me"])
    XCTAssertEqual(rows.map(\.password), ["pw", "s3cret"])
  }

  func testEmptyReplyIsNoRowsNotAnError() throws {
    XCTAssertEqual(try SigmaOSPasswordImport.rows(fromHelperPayload: payload(#"{"logins":[]}"#)).count, 0)
  }

  func testCountReplyIsParsed() throws {
    // count > 0: the import sheet offers the SigmaOS source and the data offer names saved passwords.
    XCTAssertEqual(try SigmaOSPasswordImport.count(fromHelperPayload: payload(#"{"count":36}"#)), 36)
    // count 0: none on this Mac — the source is hidden and the offer names no passwords. Not an error.
    XCTAssertEqual(try SigmaOSPasswordImport.count(fromHelperPayload: payload(#"{"count":0}"#)), 0)
    // A negative count is never sent, but is clamped rather than trusted.
    XCTAssertEqual(try SigmaOSPasswordImport.count(fromHelperPayload: payload(#"{"count":-1}"#)), 0)
  }

  func testMalformedCountReplyThrows() {
    // A reply that isn't the count shape is a failure (the caller treats a thrown/nil count as unknown, not as 0).
    XCTAssertThrowsError(try SigmaOSPasswordImport.count(fromHelperPayload: payload(#"{"logins":[]}"#)))
    XCTAssertThrowsError(try SigmaOSPasswordImport.count(fromHelperPayload: payload("not json")))
  }

  // MARK: - countWithinCap (the gate behind the import sheet and the data offer)

  func testCountWithinCapReturnsTheCountWhenItBeatsTheDeadline() async {
    // The count answers before the cap: its value comes through. The deadline is held open (its sleep never completes)
    // so the race is decided by the count alone — no real wait.
    let heldDeadline = ManualGate()
    let count = await SigmaOSPasswordImport.countWithinCap(seconds: 5, sleep: { _ in await heldDeadline.wait() },
                                                           fetch: { 7 })
    XCTAssertEqual(count, 7)
    await heldDeadline.open()  // let the parked deadline task end
  }

  func testCountWithinCapReturnsNilWhenTheCountStallsPastTheCap() async {
    // A stuck helper must not hold the sheet or offer: when the count doesn't answer by the cap, the gate comes back
    // nil (unknown). The deadline fires at once (injected sleep returns immediately) while the count is parked, so this
    // asserts the bound with no real wait — the earlier task-group version never cut the wait short here.
    let stalledCount = ManualGate()
    let count = await SigmaOSPasswordImport.countWithinCap(seconds: 5, sleep: { _ in },
                                                           fetch: { await stalledCount.wait(); return 99 })
    XCTAssertNil(count)
    await stalledCount.open()  // release the abandoned count; its late 99 is dropped
  }

  func testCountWithinCapTreatsAnUnknownCountAsNil() async {
    // The helper couldn't run, be trusted or reply (fetch nil): unknown, not 0 — so the UI neither offers passwords nor
    // claims there are none. The deadline is held open, proving the nil is the count's answer, not the cap firing.
    let heldDeadline = ManualGate()
    let count = await SigmaOSPasswordImport.countWithinCap(seconds: 5, sleep: { _ in await heldDeadline.wait() },
                                                           fetch: { nil })
    XCTAssertNil(count)
    await heldDeadline.open()
  }

  func testTheHelperRequirementPinsSigmaOSTeamAndBundleId() {
    let req = SigmaOSPasswordImport.helperRequirement
    XCTAssertTrue(req.contains(#"identifier "com.sigmaos.passwords-export""#), req)
    XCTAssertTrue(req.contains("anchor apple generic"), req)
    XCTAssertTrue(req.contains(#"certificate leaf[subject.OU] = "R4ZAXU7N3C""#), req)
    // Developer ID specifically, not just the team OU: a SigmaOS Apple Development or Distribution cert would satisfy
    // subject.OU alone, so the intermediate + leaf Developer ID markers must both be pinned.
    XCTAssertTrue(req.contains("certificate 1[field.1.2.840.113635.100.6.2.6] exists"), req)
    XCTAssertTrue(req.contains("certificate leaf[field.1.2.840.113635.100.6.1.13] exists"), req)
  }

  func testSummaryNoneFoundIsCalmNotAnError() {
    let s = SigmaOSPasswordImport.summary(found: 0, saved: 0, kept: 0, failed: 0)
    XCTAssertEqual(s.title, "No SigmaOS passwords on this Mac")
    XCTAssertEqual(s.text, "They may be on the Mac where you used SigmaOS.")
    XCTAssertEqual(s.kind, .neutral)
  }

  func testSummaryBroughtOverWithAlreadyPresentCount() {
    let s = SigmaOSPasswordImport.summary(found: 36, saved: 24, kept: 12, failed: 0)
    XCTAssertEqual(s.title, "Brought over 24 SigmaOS passwords")
    XCTAssertEqual(s.text, "12 were already in Dew")
    XCTAssertEqual(s.kind, .success)
  }

  func testSummarySingularsAndFailedSubline() {
    let s = SigmaOSPasswordImport.summary(found: 3, saved: 1, kept: 1, failed: 1)
    XCTAssertEqual(s.title, "Brought over 1 SigmaOS password")
    XCTAssertEqual(s.text, "1 was already in Dew · 1 couldn't come over")
    XCTAssertEqual(s.kind, .success)
  }

  func testSummaryAllAlreadyInDew() {
    let s = SigmaOSPasswordImport.summary(found: 4, saved: 0, kept: 4, failed: 0)
    XCTAssertEqual(s.title, "SigmaOS passwords are already in Dew")
    XCTAssertEqual(s.text, "")
    XCTAssertEqual(s.kind, .success)
  }

  func testSummaryAllFailedIsAFailure() {
    let s = SigmaOSPasswordImport.summary(found: 2, saved: 0, kept: 0, failed: 2, reason: "Keychain error")
    XCTAssertEqual(s.title, "Couldn't bring over SigmaOS passwords")
    XCTAssertEqual(s.text, "Keychain error")
    XCTAssertEqual(s.kind, .failure)
  }
}

/// A one-shot async gate: `wait()` suspends until `open()` (and returns at once after). Lets a test park one side of the
/// count-vs-deadline race so the other side decides the outcome, with no real wait.
private actor ManualGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { waiters.append($0) }
  }
  func open() {
    isOpen = true
    let pending = waiters
    waiters.removeAll()
    for w in pending { w.resume() }
  }
}
