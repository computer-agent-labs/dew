import Foundation
import XCTest
@testable import DewCore

/// The ui click specs' WindowServer keyboard check compares log lines' times with the moment it starts: the log cuts
/// times to the millisecond, and a menu takes the keyboard within the millisecond the check starts in (a test Mac,
/// 2026-11-13: `23:08:48.261` against a start of `23:08:48.2614…`).
final class LogLineTimeTests: XCTestCase {
  let times = LogLineTime()
  let line = "2026-11-13 23:08:48.261 Df WindowServer[157:8e4] [com.apple.SkyLight.processes:Focus] 966f7[StealKeyFocusReturningID]"

  func testAParsedLineLandsOnItsMillisecond() throws {
    let ms = try XCTUnwrap(times.milliseconds(ofLine: line))
    XCTAssertEqual(ms % 1000, 261)
    XCTAssertNil(times.milliseconds(ofLine: "} for reason: key thief updated 966f7 0x0-0x184d84c (Dew)"))
  }

  func testALineInTheMillisecondOfTheStartCounts() throws {
    let ms = try XCTUnwrap(times.milliseconds(ofLine: line))
    let start = Date(timeIntervalSince1970: Double(ms) / 1000 + 0.0004)
    XCTAssertGreaterThanOrEqual(ms, LogLineTime.milliseconds(start, rounding: .down))
    XCTAssertLessThan(Double(ms) / 1000, start.timeIntervalSince1970, "as Dates, the line reads as before the start")
  }

  func testALineAMillisecondBeforeTheStartDoesnt() throws {
    let ms = try XCTUnwrap(times.milliseconds(ofLine: line.replacingOccurrences(of: "48.261", with: "48.260")))
    let start = Date(timeIntervalSince1970: Double(ms + 1) / 1000 + 0.0004)
    XCTAssertLessThan(ms, LogLineTime.milliseconds(start, rounding: .down))
  }
}
