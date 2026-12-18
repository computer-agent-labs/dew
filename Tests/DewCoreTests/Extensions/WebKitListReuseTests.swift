import XCTest
@testable import DewCore

final class WebKitListReuseTests: XCTestCase {
  private let now = WebKitListReuse.Inputs(webkit: "21622", clone: "/ext/1.0|shim", disabled: "{}", sessionRules: nil)

  private func recorded(_ change: (inout WebKitListReuse.Inputs) -> Void = { _ in }) -> WebKitListReuse.Inputs {
    var inputs = now
    inputs.sessionRules = 0
    change(&inputs)
    return inputs
  }

  func testALoadReusesTheListOnlyWhenNothingItHashesChanged() {
    let rows: [(String, WebKitListReuse.Inputs?, Bool, Bool)] = [
      ("same inputs, no session rules held (a blocker with static and dynamic rules)", recorded(), true, true),
      ("session rules held at the last apply: a load starts without them", recorded { $0.sessionRules = 642 }, true, false),
      ("the last apply's session step didn't finish", recorded { $0.sessionRules = nil }, true, false),
      ("no record (a state still applying, or a mended store)", nil, true, false),
      ("no compiled list yet", recorded(), false, false),
      ("another WebKit", recorded { $0.webkit = "21621" }, true, false),
      ("the clone was made again", recorded { $0.clone = "/ext/1.1|shim" }, true, false),
      ("other static rules turned off", recorded { $0.disabled = "{\"main\":[4]}" }, true, false),
    ]
    for (label, record, listExists, reuses) in rows {
      XCTAssertEqual(WebKitListReuse.expectsReuse(recorded: record, current: now, listExists: listExists), reuses, label)
    }
  }

  func testSessionRulesHeldComesFromTheRelaysReport() {
    let rows: [(String, [String: Any], Int?)] = [
      ("held after its session call", ["ms": ["session": 3], "errors": [:], "held": ["session": ["count": 642]]], 642),
      ("nothing to send or hold", ["ms": ["session": 0], "errors": [:]], 0),
      ("only dynamic rules held", ["ms": ["session": 0], "errors": [:], "held": ["dynamic": ["count": 51]]], 0),
      ("its session step failed", ["ms": ["session": 9], "errors": ["session": "busy"]], nil),
      ("no session step (an earlier failure)", ["ms": ["rulesets": 1], "errors": [:]], nil),
    ]
    for (label, report, held) in rows {
      XCTAssertEqual(WebKitListReuse.sessionRulesHeld(report: report), held, label)
    }
  }

  func testTheRecordIsKeptUntilCleared() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "WebKitListReuseTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: WebKitListReuse.fileName + "-id")
    XCTAssertNil(WebKitListReuse.read(at: file))
    WebKitListReuse.write(recorded(), at: file)
    XCTAssertEqual(WebKitListReuse.read(at: file), recorded())
    WebKitListReuse.clear(at: file)
    XCTAssertNil(WebKitListReuse.read(at: file))
  }
}
