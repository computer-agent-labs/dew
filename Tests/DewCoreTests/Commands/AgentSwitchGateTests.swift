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

  func testOffRefusesAtOnceInADewThatDoesntAsk() {
    // Dev copies and test runs (`AgentPermissions.asks` off): off means off, as before.
    XCTAssertEqual(AgentSwitchGate().decide(["tabs"], isOn: false, asks: false, now: now), .refuse(.off))
    XCTAssertEqual(AgentSwitchGate().decide(["reply", "KQ7MZ", "done"], isOn: false, asks: false, now: now), .refuse(.off))
  }

  func testWhatDescribesDewIsAnsweredWhileOff() {
    let gate = AgentSwitchGate()
    for argv in [[], ["help"], ["HELP"], ["version"], ["catalogue"], ["js", "--help"], ["click", "-h"], ["tabs", "--help"]] {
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

  func testTurningOnEndsTheQuiet() {
    var gate = AgentSwitchGate()
    gate.declined(at: now)
    gate.turnedOn()
    XCTAssertNil(gate.quietUntil)
    // Turned off again later: the next command asks at once.
    XCTAssertEqual(gate.decide(["tabs"], isOn: false, asks: true, now: now), .ask)
  }

  func testMinutesLeftRoundUp() {
    var gate = AgentSwitchGate()
    XCTAssertEqual(gate.minutesLeft(at: now), 0)
    gate.declined(at: now)
    XCTAssertEqual(gate.minutesLeft(at: now), 5)
    XCTAssertEqual(gate.minutesLeft(at: now.addingTimeInterval(61)), 4)
    XCTAssertEqual(gate.minutesLeft(at: now.addingTimeInterval(299)), 1)
    XCTAssertEqual(gate.minutesLeft(at: now.addingTimeInterval(400)), 1, "never \"0 minutes\" in a refusal")
  }
}
