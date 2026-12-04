import XCTest
@testable import DewCore

/// The launch marks' switch and lines (`LaunchMarkLines`): off unless `DEW_LAUNCH_MARKS=1`, and the exact lines the
/// launch timing pass reads.
final class LaunchMarkLinesTests: XCTestCase {
  func testColdLinkOrderingRejectsTheLateOrMissingPreview() {
    let preview = LaunchMarkLines.mark("link.miniWindowPumped", ms: 420)
    let commands = LaunchMarkLines.mark("commands.made", ms: 420)
    let backend = LaunchMarkLines.mark("backend.installed", ms: 441)
    let confirm = LaunchMarkLines.mark("link.miniWindowConfirmed", ms: 453)
    let expected = ["link.miniWindowPumped", "commands.made", "backend.installed", "link.miniWindowConfirmed"]
    XCTAssertTrue(LaunchMarkLines.containsInOrder(expected, in: preview + commands + "engine: ready\n" + backend + confirm))
    XCTAssertFalse(LaunchMarkLines.containsInOrder(expected, in: commands + backend + preview + confirm))
    XCTAssertFalse(LaunchMarkLines.containsInOrder(expected, in: preview + commands + backend))
  }

  func testOnOnlyForExactlyOne() {
    XCTAssertTrue(LaunchMarkLines.isOn(environment: ["DEW_LAUNCH_MARKS": "1"]))
    XCTAssertFalse(LaunchMarkLines.isOn(environment: [:]), "unset is off")
    for value in ["", "0", "true", "yes", "1 ", " 1", "01"] {
      XCTAssertFalse(LaunchMarkLines.isOn(environment: ["DEW_LAUNCH_MARKS": value]), "\"\(value)\" is off")
    }
    XCTAssertFalse(LaunchMarkLines.isOn(environment: ["dew_launch_marks": "1"]), "the name is case-sensitive")
  }

  func testMarkLine() {
    XCTAssertEqual(LaunchMarkLines.mark("main.start", ms: 96.14), "dew launch: main.start 96.1 ms\n")
    XCTAssertEqual(LaunchMarkLines.mark("window.shown", ms: 615.66), "dew launch: window.shown 615.7 ms\n")
    XCTAssertEqual(LaunchMarkLines.mark("engine.made", ms: 0), "dew launch: engine.made 0.0 ms\n")
  }

  func testTotalsLine() {
    let line = LaunchMarkLines.totals("beforeShow", atMs: 584.46, rootLayouts: 2, rootLayoutMs: 23.04, pumpTurns: 41,
                                      pumpMs: 61.72, pumpMaxMs: 18.26, contexts: 3, contextsMs: 120.5)
    XCTAssertEqual(line, "dew launch step: totals.beforeShow at 584.5 ms: rootLayouts 2 took 23.0 ms; pumpTurns 41 took 61.7 ms (longest 18.3); contexts 3 took 120.5 ms\n")
  }

  func testTotalsLineWithoutEngineNumbers() {
    let line = LaunchMarkLines.totals("atDidFinish", atMs: 255.3, rootLayouts: 0, rootLayoutMs: 0, pumpTurns: -1,
                                      pumpMs: -1, pumpMaxMs: -1, contexts: -1, contextsMs: -1)
    XCTAssertEqual(line, "dew launch step: totals.atDidFinish at 255.3 ms: rootLayouts 0 took 0.0 ms; pumpTurns -1 took -1.0 ms (longest -1.0); contexts -1 took -1.0 ms\n")
  }
}
