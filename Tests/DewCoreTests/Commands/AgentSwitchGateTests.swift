import XCTest
@testable import DewCore

/// What a `dew` request gets while "Allow agents" is off (`AgentSwitchGate`): asked about in a Dew
/// that asks, refused at once in one that doesn't and during the quiet after a Not now, and let through when on or when
/// it only describes Dew.
final class AgentSwitchGateTests: XCTestCase {
  let now = Date(timeIntervalSince1970: 1_000_000)

  func testOnRunsEverything() {
    let gate = AgentSwitchGate()
    XCTAssertEqual(gate.decide(["js", "document.title"], isOn: true, asks: true, now: now), .run)
    XCTAssertEqual(gate.decide(["tabs"], isOn: true, asks: false, now: now), .run)
    // A Not now doesn't hold once the switch is on.
    var declined = AgentSwitchGate()
    declined.declined(at: now)
    XCTAssertEqual(declined.decide(["tabs"], isOn: true, asks: true, now: now), .run)
  }

  func testOffAsksInADewThatAsks() {
    let gate = AgentSwitchGate()
    // `dew reply` too, since it shouldn't work while agents are off: Dew follows the agent's answer instead.
    for argv in [["tabs"], ["open", "https://example.com"], ["status"], ["batch"], ["connect"], ["session", "start"], ["reply", "KQ7MZ", "done"]] {
      XCTAssertEqual(gate.decide(argv, isOn: false, asks: true, now: now), .ask, "\(argv)")
    }
  }

  func testDewAgentRunsWhateverTheSwitchSays() {
    // Dew Agent goes with Ask Dew, not the outside agents' switch: never asked, refused, quieted or paused by it.
    var gate = AgentSwitchGate()
    XCTAssertEqual(gate.decide(["text"], isOn: false, asks: true, dewAgent: true, now: now), .run, "a Dew that asks")
    XCTAssertEqual(gate.decide(["click", "@3"], isOn: false, asks: false, dewAgent: true, now: now), .run, "one that doesn't")
    gate.declined(at: now)
    XCTAssertEqual(gate.decide(["text"], isOn: false, asks: true, dewAgent: true, now: now), .run, "after a Not now")
    XCTAssertEqual(gate.decide(["text"], isOn: false, asks: true, now: now), .refuse(.notNow), "an outside agent still waits")
    gate.paused = true
    XCTAssertEqual(gate.decide(["text"], isOn: false, asks: true, dewAgent: true, now: now), .run, "paused")
  }

  func testOffRefusesAtOnceInADewThatDoesntAsk() {
    // Dev copies and test runs (`AgentPermissions.asks` off): off means off, as before.
    XCTAssertEqual(AgentSwitchGate().decide(["tabs"], isOn: false, asks: false, now: now), .refuse(.off))
    XCTAssertEqual(AgentSwitchGate().decide(["reply", "KQ7MZ", "done"], isOn: false, asks: false, now: now), .refuse(.off))
  }

  func testWhatDescribesDewIsAnsweredWhileOff() {
    let gate = AgentSwitchGate()
    // The catalog's old name: a `dew mcp` from before the update gets its restart answer, never a question.
    // lint: spelling-ok the catalog's old name
    for argv in [[], ["help"], ["HELP"], ["version"], ["catalog"], ["catalogue"], ["js", "--help"], ["click", "-h"], ["tabs", "--help"]] {
      XCTAssertEqual(gate.decide(argv, isOn: false, asks: true, now: now), .run, "\(argv)")
      XCTAssertEqual(gate.decide(argv, isOn: false, asks: false, now: now), .run, "\(argv) in a Dew that doesn't ask")
    }
    // `--help` after `--` is the command's text, not a request for help.
    XCTAssertEqual(gate.decide(["type", "--", "--help"], isOn: false, asks: true, now: now), .ask)
    XCTAssertEqual(gate.decide(["js", "help"], isOn: false, asks: true, now: now), .ask)
    // Nor is one that's an option's value, which `DewCommands.handle` reads as that value: it would run the command.
    XCTAssertEqual(gate.decide(["tabs", "--tab", "--help"], isOn: false, asks: true, now: now), .ask)
    XCTAssertEqual(gate.decide(["settings", "set", "command-line", "on", "-t", "-h"], isOn: false, asks: true, now: now), .ask)
    XCTAssertEqual(gate.decide(["click", "--selector", "-h"], isOn: false, asks: true, now: now), .ask)
    // Arguments that don't parse aren't help either.
    XCTAssertEqual(gate.decide(["tabs", "--tab"], isOn: false, asks: true, now: now), .ask)
  }

  func testSignedOutRefusesRatherThanAskOnACardNobodySees() {
    var gate = AgentSwitchGate()
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: true, signedOut: true, now: now), .refuse(.signedOut))
    XCTAssertEqual(gate.decide(["help"], isOn: false, asks: true, signedOut: true, now: now), .run, "help still answers")
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: false, signedOut: true, now: now), .refuse(.off), "a Dew that doesn't ask: off")
    gate.declined(at: now)
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: true, signedOut: true, now: now), .refuse(.signedOut))
  }

  func testNotNowIsQuietForItsPeriodThenAsksAgain() {
    var gate = AgentSwitchGate()
    gate.declined(at: now)
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: true, now: now), .refuse(.notNow))
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: true, now: now.addingTimeInterval(AgentSwitchGate.quietPeriod - 1)), .refuse(.notNow))
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: true, now: now.addingTimeInterval(AgentSwitchGate.quietPeriod)), .ask)
    // Help still answers during the quiet.
    XCTAssertEqual(gate.decide(["help"], isOn: false, asks: true, now: now), .run)
    XCTAssertEqual(AgentSwitchGate.quietPeriod, 300, "five minutes")
  }

  func testEveryNotNowAfterTheFirstIsQuietForADay() {
    var gate = AgentSwitchGate()
    gate.declined(at: now)
    let second = now.addingTimeInterval(AgentSwitchGate.quietPeriod)
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: true, now: second), .ask, "five minutes on, Dew asks again")
    gate.declined(at: second)
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: true, now: second.addingTimeInterval(AgentSwitchGate.laterQuietPeriod - 1)),
                   .refuse(.notNow), "the second Not now holds for a day")
    let third = second.addingTimeInterval(AgentSwitchGate.laterQuietPeriod)
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: true, now: third), .ask)
    gate.declined(at: third)
    XCTAssertEqual(gate.quietUntil, third.addingTimeInterval(AgentSwitchGate.laterQuietPeriod), "and every one after it")
    XCTAssertEqual(AgentSwitchGate.laterQuietPeriod, 24 * 60 * 60)
  }

  func testAQuietSetWhileTheClockWasAheadEndsWhenItsPutRight() {
    var gate = AgentSwitchGate()
    gate.declined(at: now.addingTimeInterval(3 * 24 * 60 * 60))
    gate.declined(at: now.addingTimeInterval(3 * 24 * 60 * 60))
    // The clock, three days ahead when Not now was said, is put right: no "72 hours" of refusals.
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: true, now: now), .ask)
    XCTAssertEqual(gate.minutesLeft(at: now), 0)
    // A small correction (a minute back) doesn't end it, and the refusal says what's left.
    gate.declined(at: now.addingTimeInterval(60))
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: true, now: now), .refuse(.notNow))
    XCTAssertEqual(gate.timeLeftText(at: now), "25 hours", "a day from a minute ahead, rounded up")
  }

  func testTurningOnEndsTheQuietAndShortensTheNextOne() {
    var gate = AgentSwitchGate()
    gate.declined(at: now)
    gate.declined(at: now)
    gate.turnedOn()
    XCTAssertNil(gate.quietUntil)
    // Turned off again later: the next command asks at once, and its Not now is five minutes again.
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: true, now: now), .ask)
    gate.declined(at: now)
    XCTAssertEqual(gate.quietUntil, now.addingTimeInterval(AgentSwitchGate.quietPeriod))
  }

  func testTheQuietHoldsAcrossARelaunch() throws {
    let suite = "AgentSwitchGateTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    XCTAssertEqual(AgentSwitchGate(defaults: defaults), AgentSwitchGate(), "nothing saved: asks at once")
    var gate = AgentSwitchGate()
    gate.declined(at: now)
    gate.save(to: defaults)
    var relaunched = AgentSwitchGate(defaults: defaults)
    XCTAssertEqual(relaunched, gate)
    XCTAssertEqual(relaunched.decide(["tabs"], isOn: false, asks: true, now: now.addingTimeInterval(60)), .refuse(.notNow))
    // The step is kept too: the next Not now after a relaunch is the day-long one.
    relaunched.declined(at: now.addingTimeInterval(AgentSwitchGate.quietPeriod))
    relaunched.save(to: defaults)
    XCTAssertEqual(AgentSwitchGate(defaults: defaults).quietUntil,
                   now.addingTimeInterval(AgentSwitchGate.quietPeriod + AgentSwitchGate.laterQuietPeriod))
    relaunched.paused = true
    relaunched.save(to: defaults)
    relaunched = AgentSwitchGate(defaults: defaults)
    XCTAssertEqual(relaunched.decide(["tabs"], isOn: false, asks: true, now: .distantFuture), .refuse(.off))
    XCTAssertEqual(relaunched.decide(["help"], isOn: false, asks: true), .run)
    // Turned on: nothing left saved.
    relaunched.turnedOn()
    relaunched.save(to: defaults)
    XCTAssertEqual(AgentSwitchGate(defaults: defaults), AgentSwitchGate())
  }

  func testMinutesLeftRoundUp() {
    var gate = AgentSwitchGate()
    XCTAssertEqual(gate.minutesLeft(at: now), 0)
    gate.declined(at: now)
    XCTAssertEqual(gate.minutesLeft(at: now), 5)
    XCTAssertEqual(gate.minutesLeft(at: now.addingTimeInterval(61)), 4)
    XCTAssertEqual(gate.minutesLeft(at: now.addingTimeInterval(299)), 1)
    XCTAssertEqual(gate.minutesLeft(at: now.addingTimeInterval(400)), 1, "never \"0 minutes\" in a refusal")
    XCTAssertEqual(gate.timeLeftText(at: now), "5 minutes")
    XCTAssertEqual(gate.timeLeftText(at: now.addingTimeInterval(299)), "1 minute")
    gate.declined(at: now)
    XCTAssertEqual(gate.timeLeftText(at: now), "24 hours", "a day's quiet is said in hours")
    XCTAssertEqual(gate.timeLeftText(at: now.addingTimeInterval(AgentSwitchGate.laterQuietPeriod - 3600)), "1 hour")
    XCTAssertEqual(gate.timeLeftText(at: now.addingTimeInterval(AgentSwitchGate.laterQuietPeriod - 3540)), "59 minutes")
  }
}
