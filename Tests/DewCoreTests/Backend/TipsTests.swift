import XCTest
@testable import DewCore

/// `Tips` on one Mac: what counts as seen, the Tips switch, what comes along from before, the account's last active day
/// and the rule for coming back to a new Mac after a long time.
@MainActor
final class TipsTests: XCTestCase {
  private let day: Double = 24 * 60 * 60
  private let t0: Double = 1_793_000_000
  private var on = true

  private func tips(_ defaults: UserDefaults = SyncFixtures.defaults(), newHere: Bool = false) -> Tips {
    Tips(defaults: defaults, isOn: { [unowned self] in self.on }, newHere: newHere, now: Date(timeIntervalSince1970: t0), calendar: utc)
  }

  private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
  }

  private func at(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }

  func testATipShowsUntilSeenAndAgainAfterReset() {
    let t = tips()
    XCTAssertTrue(t.shouldShow(.miniWindowLinks))
    t.markSeen(.miniWindowLinks, now: at(t0 + 1))
    XCTAssertFalse(t.shouldShow(.miniWindowLinks))
    t.resetAll(now: at(t0 + 2))
    XCTAssertTrue(t.shouldShow(.miniWindowLinks), "Reset tips")
    t.markSeen(.miniWindowLinks, now: at(t0 + 3))
    XCTAssertFalse(t.shouldShow(.miniWindowLinks), "seen again after the reset")
  }

  func testTipsOffShowsNone() {
    let t = tips()
    on = false
    XCTAssertFalse(t.shouldShow(.miniWindowLinks))
    XCTAssertFalse(t.isSeen(.miniWindowLinks), "nothing was marked seen")
    on = true
    XCTAssertTrue(t.shouldShow(.miniWindowLinks))
  }

  func testItKeepsWhatWasRememberedBefore() {
    let defaults = SyncFixtures.defaults()
    defaults.set(true, forKey: Tips.legacyMiniWindowKey)

    let t = tips(defaults)
    XCTAssertTrue(t.isSeen(.miniWindowLinks))
    XCTAssertNil(defaults.object(forKey: Tips.legacyMiniWindowKey), "the old flag goes")
    XCTAssertNil(t.stored.arrived, "not new here")

    // The next launch reads its own state, whatever else says.
    t.resetAll(now: at(t0 + 5))
    let again = tips(defaults, newHere: true)
    XCTAssertEqual(again.stored, t.stored)
    XCTAssertFalse(again.isSeen(.miniWindowLinks))
  }

  func testTheActiveDayIsNotedOnceADay() {
    let t = tips()
    t.noteActive(now: at(t0))
    XCTAssertEqual(t.stored.active, t0)
    t.noteActive(now: at(t0 + 60))
    XCTAssertEqual(t.stored.active, t0, "same day")
    let tomorrow = utc.startOfDay(for: at(t0)).timeIntervalSince1970 + day + 10
    t.noteActive(now: at(tomorrow))
    XCTAssertEqual(t.stored.active, tomorrow)
    t.noteActive(now: at(tomorrow - 3 * day))
    XCTAssertEqual(t.stored.active, tomorrow, "never back")
  }

  func testSyncedTimesOnlyGrow() {
    let t = tips()
    t.resetAll(now: at(t0 + 50))
    t.markSeen(.miniWindowLinks, now: at(t0 + 100))
    t.noteActive(now: at(t0 + 100))
    // "lookItUp": an older build's tip (Look it up's, which this build doesn't have).
    t.applySynced(seen: [Tip.miniWindowLinks.rawValue: t0 + 20, "lookItUp": t0 + 10, "fromANewerBuild": t0], resetAll: t0 + 5,
                  active: t0 - day)
    XCTAssertEqual(t.stored.seen, [Tip.miniWindowLinks.rawValue: t0 + 100], "the larger; a tip this build doesn't have isn't kept")
    XCTAssertEqual(t.stored.resetAll, t0 + 50)
    XCTAssertEqual(t.stored.active, t0 + 100)
    t.applySynced(seen: [:], resetAll: t0 + 200, active: nil)
    XCTAssertTrue(t.shouldShow(.miniWindowLinks), "a reset from another Mac")
  }

  func testAClockAheadOrBehindDoesNotKeepATipShowingOrOutliveAReset() {
    let t = tips()
    // A reset from a Mac whose clock is an hour ahead.
    t.applySynced(seen: [:], resetAll: t0 + 3600, active: nil)
    XCTAssertTrue(t.shouldShow(.miniWindowLinks))
    t.markSeen(.miniWindowLinks, now: at(t0))
    XCTAssertFalse(t.shouldShow(.miniWindowLinks), "seen here now answers it, whatever the time")
    // A tip seen on a Mac whose clock is an hour ahead, then a reset here.
    t.applySynced(seen: [Tip.miniWindowLinks.rawValue: t0 + 7200], resetAll: nil, active: nil)
    XCTAssertFalse(t.shouldShow(.miniWindowLinks))
    t.resetAll(now: at(t0 + 10))
    XCTAssertTrue(t.shouldShow(.miniWindowLinks), "the reset undoes it")
    t.markSeen(.miniWindowLinks, now: at(t0 + 20))
    XCTAssertFalse(t.shouldShow(.miniWindowLinks))
  }

  func testComingToANewMacAfterSixtyDaysShowsTheTeachingTipsAgainHere() {
    let t = tips(newHere: true)
    XCTAssertEqual(t.stored.arrived, t0)
    t.applySynced(seen: [Tip.miniWindowLinks.rawValue: t0 - 90 * day], resetAll: nil, active: t0 - 60 * day)
    XCTAssertTrue(t.shouldShow(.miniWindowLinks), "seen before the time away")
    XCTAssertNil(t.stored.arrived, "decided once")
    XCTAssertEqual(t.stored.resetAway, t0)
    XCTAssertEqual(t.stored.active, t0 - 60 * day, "the account's, until this Mac notes today")

    // Later syncs don't decide again.
    t.markSeen(.miniWindowLinks, now: at(t0 + 20))
    t.applySynced(seen: [:], resetAll: nil, active: t0 - 400 * day)
    XCTAssertFalse(t.shouldShow(.miniWindowLinks))

    // Seen here before the account's tips came in (the join's first sync): it stays seen.
    let seenHere = tips(newHere: true)
    seenHere.markSeen(.miniWindowLinks, now: at(t0 + 10))
    seenHere.applySynced(seen: [Tip.miniWindowLinks.rawValue: t0 - 90 * day], resetAll: nil, active: t0 - 60 * day)
    XCTAssertFalse(seenHere.shouldShow(.miniWindowLinks), "seen on this Mac since")
  }

  func testALessThanSixtyDayGapAnUnknownOneOrAMacUsedBeforeShowsNothingAgain() {
    let recent = tips(newHere: true)
    recent.applySynced(seen: [Tip.miniWindowLinks.rawValue: t0 - 90 * day], resetAll: nil, active: t0 - 59 * day)
    XCTAssertFalse(recent.shouldShow(.miniWindowLinks), "59 days")
    XCTAssertNil(recent.stored.resetAway)

    let unknown = tips(newHere: true)
    unknown.applySynced(seen: [Tip.miniWindowLinks.rawValue: t0 - 90 * day], resetAll: nil, active: nil)
    XCTAssertFalse(unknown.shouldShow(.miniWindowLinks), "the account's last activity isn't known")
    XCTAssertNil(unknown.stored.arrived)

    let usedHere = tips(newHere: false)
    usedHere.applySynced(seen: [Tip.miniWindowLinks.rawValue: t0 - 900 * day], resetAll: nil, active: t0 - 800 * day)
    XCTAssertFalse(usedHere.shouldShow(.miniWindowLinks), "the same Mac never resets")
  }
}

/// Tips between Macs (live sync's `tips` record).
@MainActor
final class TipsSyncTests: XCTestCase {
  private var server: FakeLiveServer!
  private let day: Double = 24 * 60 * 60

  override func setUp() async throws {
    server = FakeLiveServer()
  }

  private func at(_ mac: LiveMac) -> Date { Date(timeIntervalSince1970: mac.clock) }

  func testASeenTipAndAResetReachTheOtherMac() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    try await a.start()
    try await b.start()
    a.tips.markSeen(.miniWindowLinks, now: at(a))
    try await Task.sleep(for: .milliseconds(20))
    try await a.round()
    try await b.round()
    XCTAssertFalse(b.tips.shouldShow(.miniWindowLinks), "seen on any Mac is seen")

    b.tips.resetAll(now: at(b))
    try await Task.sleep(for: .milliseconds(20))
    try await b.round()
    try await a.round()
    XCTAssertTrue(a.tips.shouldShow(.miniWindowLinks), "Reset tips reaches every Mac")
    let row = try XCTUnwrap(server.row(LiveSyncRecords.tips, LiveSyncRecords.tipsID))
    XCTAssertNil(row.fields["arrived"], "this Mac's own stays")
    XCTAssertNil(row.fields["resetAway"])
    try await Task.sleep(for: .milliseconds(20))
    try await a.round()
    XCTAssertFalse(a.live.state.hasPending, "what came down isn't sent back")
  }

  func testAClockBehindDoesNotUndoASeenTip() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server, clock: 1_793_000_000 - 3600)
    try await a.start()
    try await b.start()
    a.tips.markSeen(.miniWindowLinks, now: at(a))
    let seen = try XCTUnwrap(a.tips.stored.seen[Tip.miniWindowLinks.rawValue])
    try await Task.sleep(for: .milliseconds(20))
    try await a.round()
    // B saw it too, by its clock an hour earlier, and sends that after A's.
    b.tips.markSeen(.miniWindowLinks, now: at(b))
    try await Task.sleep(for: .milliseconds(20))
    try await b.round()
    try await a.round()
    try await b.round()
    XCTAssertEqual(a.tips.stored.seen[Tip.miniWindowLinks.rawValue], seen)
    XCTAssertEqual(b.tips.stored.seen[Tip.miniWindowLinks.rawValue], seen, "the later time wins on both")
  }

  func testANewMacAfterSixtyDaysAwayShowsTipsAgainThereOnly() async throws {
    let a = await LiveMac("mac-a", server: server)
    try await a.start()
    a.tips.noteActive(now: at(a))
    a.tips.markSeen(.miniWindowLinks, now: at(a))
    try await Task.sleep(for: .milliseconds(20))
    try await a.round()

    let c = await LiveMac("mac-c", server: server, clock: a.clock + 61 * day, newHere: true)
    // Used on the new Mac before its first sync: this Mac's own day isn't the account's from before.
    c.tips.noteActive(now: at(c))
    try await c.start()
    XCTAssertTrue(c.tips.shouldShow(.miniWindowLinks), "the new Mac teaches again")
    try await Task.sleep(for: .milliseconds(20))
    try await c.round()
    try await a.round(after: 61 * day)
    XCTAssertFalse(a.tips.shouldShow(.miniWindowLinks), "the Mac used before doesn't reset")
    XCTAssertEqual(a.tips.stored.active, c.tips.stored.active, "and learns the account was active")
  }

  func testANewMacSoonAfterOrAMacUsedBeforeShowsNothingAgain() async throws {
    let a = await LiveMac("mac-a", server: server)
    try await a.start()
    a.tips.noteActive(now: at(a))
    a.tips.markSeen(.miniWindowLinks, now: at(a))
    try await Task.sleep(for: .milliseconds(20))
    try await a.round()

    let soon = await LiveMac("mac-c", server: server, clock: a.clock + 30 * day, newHere: true)
    try await soon.start()
    XCTAssertFalse(soon.tips.shouldShow(.miniWindowLinks), "30 days")

    // A comes back after 100 days, on its own Mac.
    try await a.relaunch()
    a.clock += 100 * day
    a.tips.noteActive(now: at(a))
    try await a.round()
    XCTAssertFalse(a.tips.shouldShow(.miniWindowLinks), "the same Mac never resets")
  }

  /// A Mac whose build had no tips took the record in and left it. Updated (`v9-tips`), it takes it in, rather than
  /// sending its own empty tips over the account's.
  func testAMacThatUpdatesKeepsTheTipsItSawBefore() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    try await a.start()
    try await b.start()
    a.tips.markSeen(.miniWindowLinks, now: at(a))
    try await Task.sleep(for: .milliseconds(20))
    try await a.round()
    try await b.round()
    // What the older build kept: the row, applied, and no tips of its own.
    b.defaults.removeObject(forKey: Tips.defaultsKey)
    b.reloadTips()
    try await b.database.writer.write { try AppDatabase.applyLearnedRecords($0, keys: "key = 'tips/all'") }
    try await b.relaunch()
    try await b.round()
    XCTAssertTrue(b.tips.isSeen(.miniWindowLinks))
    XCTAssertNotNil(server.row(LiveSyncRecords.tips, LiveSyncRecords.tipsID)?.fields[Tip.miniWindowLinks.rawValue] as? Double,
                    "the account's stays")
  }

  /// "Reset account" deletes the record: this Mac's stays and goes up again.
  func testADeleteOfTheRecordIsLetGo() async throws {
    let a = await LiveMac("mac-a", server: server)
    try await a.start()
    a.tips.markSeen(.miniWindowLinks, now: at(a))
    try await Task.sleep(for: .milliseconds(20))
    try await a.round()
    server.injectDelete(LiveSyncRecords.tips, LiveSyncRecords.tipsID, device: "mac-old", at: a.clock * 1000 + 5000)
    try await a.round(after: 10)
    XCTAssertTrue(a.tips.isSeen(.miniWindowLinks))
    try await Task.sleep(for: .milliseconds(20))
    try await a.round()
    XCTAssertNil(server.row(LiveSyncRecords.tips, LiveSyncRecords.tipsID)?.deletedAt, "sent again")
  }
}
