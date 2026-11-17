import XCTest
@testable import DewCore

/// The quit marks (`DEW_QUIT_MARKS=1`): the switch and the exact lines the quit timing pass reads.
final class QuitMarksTests: XCTestCase {
  func testOnlyOneTurnsTheMarksOn() {
    XCTAssertTrue(QuitMarks.isEnabled(environment: ["DEW_QUIT_MARKS": "1"]))
    for value in ["", "0", "true", "yes", "2", " 1"] {
      XCTAssertFalse(QuitMarks.isEnabled(environment: ["DEW_QUIT_MARKS": value]), value)
    }
    XCTAssertFalse(QuitMarks.isEnabled(environment: [:]))
    XCTAssertFalse(QuitMarks.isEnabled(environment: ["DEW_LAUNCH_MARKS": "1"]))
  }

  func testLinesMatchTheLaunchMarksForm() {
    XCTAssertEqual(QuitMarks.line("quit.keyDown", ms: 12_345.678), "dew quit: quit.keyDown 12345.7 ms\n")
    XCTAssertEqual(QuitMarks.line("engine.cefShutdownEnd", ms: 0), "dew quit: engine.cefShutdownEnd 0.0 ms\n")
    XCTAssertEqual(QuitMarks.stepLine("helpers 6 running at the quit's start"), "dew quit step: helpers 6 running at the quit's start\n")
  }
}
