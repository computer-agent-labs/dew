import AppKit
import LocalAuthentication
import XCTest
@testable import DewCore

/// Settings › Passwords & AutoFill's one unlock for its passwords and cards lists: shared, 5 minutes idle, ended by
/// sleep or a locked screen, never opened by a failed check. A controlled clock and timer queue: no real waits.
@MainActor
final class ManagerUnlockTests: XCTestCase {
  private var now = Date(timeIntervalSinceReferenceDate: 1_000)
  private var timers: [(at: Date, fire: @MainActor () -> Void, id: Int)] = []
  private var nextTimer = 0
  private var prompts = 0
  private var answer = true

  /// When a key or click last came on the whole Mac (the shared unlock's idle source).
  private var macInput = Date(timeIntervalSinceReferenceDate: 1_000)

  private func makeUnlock(limit: TimeInterval? = ManagerUnlock.idleLimit, macIdle: Bool = false) -> ManagerUnlock {
    ManagerUnlock(limit: limit, countsMacIdle: macIdle, macIdle: { [unowned self] in now.timeIntervalSince(macInput) },
                  now: { [unowned self] in now }, schedule: { [unowned self] after, fire in
      nextTimer += 1
      let id = nextTimer
      timers.append((now.addingTimeInterval(after), fire, id))
      return { [unowned self] in timers.removeAll { $0.id == id } }
    })
  }

  /// Moves the clock on, firing the timers due on the way, in order.
  private func advance(_ seconds: TimeInterval) {
    let end = now.addingTimeInterval(seconds)
    while let due = timers.filter({ $0.at <= end }).min(by: { $0.at < $1.at }) {
      timers.removeAll { $0.id == due.id }
      now = due.at
      due.fire()
    }
    now = end
  }

  private func open(_ unlock: ManagerUnlock) async -> Bool {
    await unlock.unlock { [unowned self] in
      prompts += 1
      return answer
    }
  }

  func testOneUnlockOpensBothListsUntilFiveIdleMinutes() async {
    let unlock = makeUnlock()
    var changes: [Bool] = []
    unlock.onChange = { changes.append($0) }

    let passwords = await open(unlock)
    XCTAssertTrue(passwords)
    advance(60)
    let cards = await open(unlock)  // the Cards tab, a minute later
    advance(60)
    let passwordsAgain = await open(unlock)  // back to Passwords (or Settings opened again)
    XCTAssertTrue(cards && passwordsAgain)
    XCTAssertEqual(prompts, 1, "one Touch ID prompt covers both tabs")

    // Opening a tab and clicking in the list count as activity: the limit runs from the last of them.
    advance(240)
    unlock.touch()
    advance(299)
    XCTAssertTrue(unlock.isUnlocked, "4:59 after the last click")
    advance(1)
    XCTAssertFalse(unlock.isUnlocked, "an open list locks itself at 5 idle minutes")
    XCTAssertEqual(changes, [true, false])
    XCTAssertTrue(timers.isEmpty)

    let after = await open(unlock)
    XCTAssertTrue(after)
    XCTAssertEqual(prompts, 2, "asks again once it has expired")
  }

  /// Shared with fills and copies where Touch ID can't answer: one password answer lasts until the Mac has been idle for
  /// the chosen time, any app's keys and clicks counting; "When the Mac locks" has no idle limit; a new choice, or back
  /// to the lists' own 5 minutes (Every time, Touch ID back), asks again; the lists' own doesn't count the Mac's input.
  func testSharedUnlockCountsIdleOnTheWholeMac() async {
    let unlock = makeUnlock(limit: PasswordsUnlockLimit.fifteenMinutes.limit, macIdle: true)
    let first = await open(unlock)
    XCTAssertTrue(first)
    advance(14 * 60)
    macInput = now  // typing in another app
    advance(14 * 60)
    let second = await open(unlock)
    XCTAssertTrue(second)
    XCTAssertEqual(prompts, 1, "28 minutes in, but never 15 idle")
    macInput = now
    advance(15 * 60 - 1)
    XCTAssertTrue(unlock.isUnlocked)
    advance(1)
    XCTAssertFalse(unlock.isUnlocked, "15 idle minutes on the Mac lock it")
    XCTAssertTrue(timers.isEmpty)

    unlock.set(limit: PasswordsUnlockLimit.untilLock.limit, countsMacIdle: true)
    let third = await open(unlock)
    XCTAssertTrue(third)
    XCTAssertTrue(timers.isEmpty, "no idle limit: no timer")
    advance(24 * 60 * 60)
    let fourth = await open(unlock)
    XCTAssertTrue(fourth && unlock.isLive)
    XCTAssertEqual(prompts, 2)

    unlock.set(limit: PasswordsUnlockLimit.oneHour.limit, countsMacIdle: true)
    XCTAssertFalse(unlock.isUnlocked, "a new choice asks again")
    let fifth = await open(unlock)
    XCTAssertTrue(fifth)
    unlock.set(limit: PasswordsUnlockLimit.oneHour.limit, countsMacIdle: true)  // the same choice read again at the next use
    XCTAssertTrue(unlock.isUnlocked)
    XCTAssertEqual(prompts, 3)

    unlock.set(limit: ManagerUnlock.idleLimit, countsMacIdle: false)
    XCTAssertFalse(unlock.isUnlocked, "back to the lists' own (Every time, Touch ID back) asks again")
    let sixth = await open(unlock)
    XCTAssertTrue(sixth)
    advance(4 * 60)
    macInput = now  // typing in another app doesn't keep the lists open
    advance(60)
    XCTAssertFalse(unlock.isUnlocked, "the lists' 5 minutes count only activity in them")
    XCTAssertEqual(prompts, 4)
  }

  func testSleepOrALockedScreenEndsTheUnlock() async {
    let workspace = NotificationCenter()
    let distributed = NotificationCenter()
    for limit in [ManagerUnlock.idleLimit, nil] {  // the lists', and fills' "When the Mac locks"
      let unlock = makeUnlock(limit: limit, macIdle: limit == nil)
      unlock.observeSystemLocks(workspace: workspace, distributed: distributed)
      for (center, name) in [(workspace, NSWorkspace.willSleepNotification), (workspace, NSWorkspace.screensDidSleepNotification),
                             (workspace, NSWorkspace.sessionDidResignActiveNotification), (distributed, ManagerUnlock.screenLocked)] {
        let opened = await open(unlock)
        XCTAssertTrue(opened && unlock.isUnlocked, name.rawValue)
        center.post(name: name, object: nil)
        XCTAssertFalse(unlock.isUnlocked, "\(name.rawValue) locks at once")
        XCTAssertTrue(timers.isEmpty, name.rawValue)
      }
    }
    XCTAssertEqual(prompts, 8, "each reopening asked again")
  }

  func testAFailedOrCancelledCheckDoesNotUnlock() async {
    let unlock = makeUnlock()
    answer = false
    let first = await open(unlock)
    XCTAssertFalse(first)
    XCTAssertFalse(unlock.isUnlocked)
    unlock.touch()  // a click on the lock view
    XCTAssertFalse(unlock.isUnlocked)
    answer = true
    let second = await open(unlock)
    XCTAssertTrue(second)
    XCTAssertEqual(prompts, 2, "the next tab asks again")
  }

  func testATabOpenedDuringThePromptWaitsForItInsteadOfAskingAgain() async {
    let unlock = makeUnlock()
    var resume: CheckedContinuation<Bool, Never>?
    let ask: @MainActor () async -> Bool = { [unowned self] in
      prompts += 1
      if resume != nil { return false }  // a second prompt: the tab asked again instead of waiting
      return await withCheckedContinuation { resume = $0 }
    }
    let passwords = Task { await unlock.unlock(authenticate: ask) }
    while resume == nil { await Task.yield() }
    let cards = Task { await unlock.unlock(authenticate: ask) }
    for _ in 0..<10 { await Task.yield() }
    resume?.resume(returning: true)
    let results = await (passwords.value, cards.value)
    XCTAssertTrue(results.0 && results.1)
    XCTAssertEqual(prompts, 1)
  }

  /// The lock's Touch ID glyph: Touch ID's own failures leave the password; a cancel by the system (Dew in the
  /// background) or by the lock only ends the wait, which starts again when the lock is in front.
  func testEmbeddedTouchIDOutcomeOfEachError() {
    let rows: [(LAError.Code?, EmbeddedTouchIDResult)] = [
      (.authenticationFailed, .usePassword), (.biometryLockout, .usePassword), (.biometryNotAvailable, .usePassword),
      (.biometryNotEnrolled, .usePassword), (.biometryDisconnected, .usePassword), (.biometryNotPaired, .usePassword),
      (.passcodeNotSet, .usePassword), (.userFallback, .usePassword),
      (.systemCancel, .stopped), (.appCancel, .stopped), (.userCancel, .stopped), (.invalidContext, .stopped),
      (.notInteractive, .stopped), (nil, .stopped),
    ]
    for (code, expected) in rows {
      XCTAssertEqual(EmbeddedTouchIDResult.outcome(of: code), expected, "\(String(describing: code))")
    }
  }
}
