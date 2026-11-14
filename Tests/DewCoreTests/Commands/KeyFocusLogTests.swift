import Foundation
import XCTest
@testable import DewCore

/// WindowServer's lines for a menu that takes the keyboard and gives it back, as a test Mac (macOS 26.7) and the
/// macOS 15 VM logged them (2026-11-13/14), read the way the ui click specs' keyboard check reads them.
final class KeyFocusLogTests: XCTestCase {
  let times = LogLineTime()

  /// macOS 26 and later, default level: the thief is the policy update's last line.
  let thief = """
  2026-11-13 23:08:48.261 Df WindowServer[157:8e4] [com.apple.SkyLight.processes:Focus] 966f7[StealKeyFocusReturningID]: [DeferringManager] Updating policy {
      advicePolicy: .keyThief;
      keyThiefConnectionID: 966F7;
  } for reason: key thief updated 966f7 0x0-0x184d84c (Dew Vm Macos15 (Dev))
  2026-11-13 23:08:48.891 Df WindowServer[157:8e4] [com.apple.SkyLight.processes:Focus] 966f7[ReleaseKeyFocusWithID]: [DeferringManager] Updating policy {
      advicePolicy: .frontmost;
  } for reason: key thief updated 0
  """

  /// macOS 15, info level: by connection only.
  let focus = """
  2026-11-14 09:58:06.009 I  WindowServer[150:2e2] [com.apple.SkyLight:processes] 3c707[StealKeyFocusReturningID]: Telling connection 2011F of <private> that it has lost key focus to <private>  (lost typingFocus = 0).
  2026-11-14 09:58:06.629 I  WindowServer[150:2e2] [com.apple.SkyLight:processes] 3c707[ReleaseKeyFocusWithID]: releaseKeyFocus: connectionToReleaseKeyFocus=3C707 / 'Dew Vm Macos15 (Dev)'
  2026-11-14 09:58:06.629 I  WindowServer[150:2e2] [com.apple.SkyLight:processes] 3c707[ReleaseKeyFocusWithID]: Telling connection 2011F of <private> that keyFocus is being returned (getting typingFocus = 1).
  """

  func from(_ stamp: String) -> Int { times.milliseconds(ofLine: stamp)! }

  func testMacOS26ThiefLines() {
    let t = KeyFocusLog.tally(thief, asn: "0x0-0x184d84c", connection: "966f7", from: from("2026-11-13 23:08:48.000"))
    XCTAssertEqual(t, .init(taken: 1, back: true, format: "key thief"))
    XCTAssertEqual(KeyFocusLog.tally(thief, asn: "0x0-0x1", connection: nil, from: from("2026-11-13 23:08:48.000")).taken, 0,
                   "another app's ASN")
  }

  func testMacOS15FocusLinesByConnection() {
    let t = KeyFocusLog.tally(focus, asn: "0x0-0x1", connection: "3c707", from: from("2026-11-14 09:58:06.000"))
    XCTAssertEqual(t, .init(taken: 1, back: true, format: "key focus"))
    let open = KeyFocusLog.tally(String(focus.split(separator: "\n")[0]), asn: "0x0-0x1", connection: "3c707",
                                 from: from("2026-11-14 09:58:06.000"))
    XCTAssertEqual(open, .init(taken: 1, back: false, format: "key focus"), "not given back yet")
    XCTAssertEqual(KeyFocusLog.tally(focus, asn: "0x0-0x1", connection: "2011f", from: from("2026-11-14 09:58:06.000")).taken, 0,
                   "another connection's steal")
    XCTAssertEqual(KeyFocusLog.tally(focus, asn: "0x0-0x1", connection: nil, from: from("2026-11-14 09:58:06.000")).taken, 0,
                   "no connection: 15's lines can't be told apart")
  }

  func testThiefLinesWinOverFocusLines() {
    let both = thief + "\n" + focus.replacingOccurrences(of: "2026-11-14 09:58:06", with: "2026-11-13 23:08:48").replacingOccurrences(of: "3c707", with: "966f7")
    XCTAssertEqual(KeyFocusLog.tally(both, asn: "0x0-0x184d84c", connection: "966f7", from: from("2026-11-13 23:08:48.000")),
                   .init(taken: 1, back: true, format: "key thief"), "a steal logged both ways counts once")
  }

  func testLinesBeforeTheStartDontCount() {
    XCTAssertEqual(KeyFocusLog.tally(focus, asn: "0x0-0x1", connection: "3c707", from: from("2026-11-14 09:58:06.010")).taken, 0)
    XCTAssertEqual(KeyFocusLog.tally(thief, asn: "0x0-0x184d84c", connection: nil, from: from("2026-11-13 23:08:48.262")).taken, 0)
  }
}
