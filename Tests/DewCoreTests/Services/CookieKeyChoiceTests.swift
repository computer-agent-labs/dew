import GRDB
import XCTest
@testable import DewCore

/// Chromium 158's cookie key protection (`CookieKeyChoice`): off only where no profile under the engine root holds a v11
/// cookie and no 158 Dew ran the data with it on; on (Chromium's default) whenever that can't be known.
final class CookieKeyChoiceTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("CookieKeyChoiceTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  /// A Chromium cookie database at `relative` holding one row per prefix.
  private func cookies(_ relative: String, _ prefixes: [String]) throws {
    let url = root.appendingPathComponent(relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let queue = try DatabaseQueue(path: url.path)
    try queue.write { db in
      try db.execute(sql: "CREATE TABLE cookies (host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB)")
      for (i, prefix) in prefixes.enumerated() {
        try db.execute(sql: "INSERT INTO cookies VALUES (?, 'sid', '', ?)",
                       arguments: ["site\(i).example", Data(prefix.utf8) + Data([0x01, 0x02, 0x03])])
      }
    }
    try queue.close()
  }

  private func choice(marker: String? = nil) -> CookieKeyChoice.Decision {
    CookieKeyChoice.decide(markerData: marker.map { Data($0.utf8) }) { CookieKeyChoice.scan(engineRoot: root) }
  }

  /// The scan, from 0.0.101's data (a 156 marker) and with no marker: what the cookie databases hold decides.
  func testTheProtectionIsOffOnlyWhereNoProfileHoldsAV11Cookie() throws {
    for marker in [#"{"chromiumMajor": 156}"#, nil] {
      // Empty or new root.
      XCTAssertEqual(choice(marker: marker).key, "v10", "new root")
      XCTAssertEqual(choice(marker: marker).record, "v10", "new root")
      // Every profile v10 (one in the older place, one in Network/).
      try cookies("A.Default/Cookies", ["v10", "v10"])
      try cookies("A.Isolated-1/Network/Cookies", ["v10"])
      XCTAssertEqual(choice(marker: marker).key, "v10", "all v10")
      XCTAssertTrue(choice(marker: marker).protectionOff)
      // A second profile, not opened since the update, next to one a 158 Dew wrote v11 into: on.
      try cookies("A.Isolated-2/Network/Cookies", ["v10", "v11"])
      XCTAssertEqual(choice(marker: marker).key, "v11", "mixed root")
      XCTAssertEqual(choice(marker: marker).record, "v11", "mixed root")
      try FileManager.default.removeItem(at: root)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    try cookies("Default/Network/Cookies", ["v11"])
    XCTAssertEqual(choice(marker: #"{"chromiumMajor": 156}"#).key, "v11", "v11 only")
  }

  /// A database that can't be read (not a database, no cookies table) leaves the protection on and records nothing,
  /// so a later launch decides again.
  func testAnUnreadableDatabaseLeavesTheProtectionOn() throws {
    try cookies("A.Default/Network/Cookies", ["v10"])
    let bad = root.appendingPathComponent("A.Isolated-1/Network/Cookies")
    try FileManager.default.createDirectory(at: bad.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("not a database, just some bytes that are long enough".utf8).write(to: bad)
    var decision = choice(marker: #"{"chromiumMajor": 156}"#)
    XCTAssertEqual(decision.key, "v11")
    XCTAssertNil(decision.record)
    guard case .unreadable("A.Isolated-1/Network/Cookies", _) = CookieKeyChoice.scan(engineRoot: root) else {
      return XCTFail("names the database it couldn't read")
    }

    try FileManager.default.removeItem(at: bad)
    let empty = try DatabaseQueue(path: bad.path)
    try empty.write { try $0.execute(sql: "CREATE TABLE meta (key TEXT)") }
    try empty.close()
    decision = choice(marker: #"{"chromiumMajor": 156}"#)
    XCTAssertEqual(decision.key, "v11", "no cookies table")
    XCTAssertNil(decision.record)
  }

  /// What the marker settles without a scan, and what it leaves to one.
  func testWhatTheMarkerSettles() throws {
    try cookies("Default/Network/Cookies", ["v10"])
    // A 158 Dew without this choice ran it: its cookies are v11 (or gone), so on, and that's recorded.
    var decision = choice(marker: #"{"chromiumMajor": 158}"#)
    XCTAssertEqual(decision.key, "v11")
    XCTAssertEqual(decision.record, "v11")
    // Recorded on: on, nothing new to record, the v10 database isn't read.
    var scanned = false
    decision = CookieKeyChoice.decide(markerData: Data(#"{"chromiumMajor": 158, "cookieKey": "v11"}"#.utf8)) {
      scanned = true
      return .noV11
    }
    XCTAssertEqual(decision.key, "v11")
    XCTAssertNil(decision.record)
    XCTAssertFalse(scanned)
    // A key this build doesn't know: on, and the file's value stays.
    decision = choice(marker: #"{"chromiumMajor": 158, "cookieKey": "v12"}"#)
    XCTAssertEqual(decision.key, "v11")
    XCTAssertNil(decision.record)
    // Recorded off is checked again: still all v10, off; a v11 row since (a downgrade and back), on.
    XCTAssertEqual(choice(marker: #"{"chromiumMajor": 158, "cookieKey": "v10"}"#).key, "v10")
    try cookies("A.Isolated-3/Cookies", ["v11"])
    decision = choice(marker: #"{"chromiumMajor": 158, "cookieKey": "v10"}"#)
    XCTAssertEqual(decision.key, "v11")
    XCTAssertEqual(decision.record, "v11")
    // A marker that isn't one is no marker: the scan decides.
    XCTAssertEqual(choice(marker: "garbage").key, "v11")
  }

  /// Off reaches the engine as one more disabled feature, after the ones already asked for (the engine merges the list
  /// with Dew's and CEF's); on adds nothing.
  func testOffAddsTheFeatureToTheDisabledList() {
    let off = CookieKeyChoice.Decision(key: "v10", record: "v10", reason: "")
    let on = CookieKeyChoice.Decision(key: "v11", record: nil, reason: "")
    let passed: [String: String?] = ["disable-features": "AsyncDns,NativeNotifications", "mute-audio": nil]
    let applied = CookieKeyChoice.applying(off, to: passed)
    XCTAssertEqual(applied["disable-features"], .some("AsyncDns,NativeNotifications,KeychainKeyProviderUserDataDirProtection"))
    XCTAssertEqual(applied["mute-audio"], .some(nil))
    XCTAssertEqual(CookieKeyChoice.applying(off, to: [:])["disable-features"], .some("KeychainKeyProviderUserDataDirProtection"))
    XCTAssertEqual(CookieKeyChoice.applying(on, to: passed), passed)
  }
}
