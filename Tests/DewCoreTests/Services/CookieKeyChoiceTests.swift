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
    // Chromium's other encrypted cookie stores count too: an extension's, and Safe Browsing's at the root.
    for store in ["B/Extension Cookies", "Safe Browsing Network/Safe Browsing Cookies"] {
      try FileManager.default.removeItem(at: root)
      try cookies("A/Cookies", ["v10"])
      try cookies(store, ["v11"])
      XCTAssertEqual(choice(marker: #"{"chromiumMajor": 156}"#).key, "v11", store)
    }
  }

  /// A database that can't be read (not a database, no cookies table) adds nothing either way: on data no 158 Dew
  /// ran, the other databases decide (all v10: off; a v11 one: on), and the log names it.
  func testAnUnreadableDatabaseAddsNoEvidence() throws {
    try cookies("A.Default/Network/Cookies", ["v10"])
    let bad = root.appendingPathComponent("A.Isolated-1/Network/Cookies")
    try FileManager.default.createDirectory(at: bad.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("not a database, just some bytes that are long enough".utf8).write(to: bad)
    var decision = choice(marker: #"{"chromiumMajor": 156}"#)
    XCTAssertEqual(decision.key, "v10")
    XCTAssertEqual(decision.record, "v10")
    XCTAssertTrue(decision.reason.contains("A.Isolated-1/Network/Cookies"), decision.reason)
    guard case let .noV11(unreadable) = CookieKeyChoice.scan(engineRoot: root), unreadable.count == 1 else {
      return XCTFail("names the one database it couldn't read")
    }

    let empty = root.appendingPathComponent("A.Isolated-2/Cookies")
    try FileManager.default.createDirectory(at: empty.deletingLastPathComponent(), withIntermediateDirectories: true)
    let queue = try DatabaseQueue(path: empty.path)
    try queue.write { try $0.execute(sql: "CREATE TABLE meta (key TEXT)") }
    try queue.close()
    XCTAssertEqual(choice(marker: #"{"chromiumMajor": 156}"#).key, "v10", "no cookies table either")
    try FileManager.default.removeItem(at: bad)
    XCTAssertEqual(choice(marker: #"{"chromiumMajor": 158}"#).key, "v10", "no cookies table holds no v11, where 158 ran too")
    // A readable v11 database after the unreadable ones still turns it on.
    try cookies("A.Isolated-3/Network/Cookies", ["v11"])
    decision = choice(marker: #"{"chromiumMajor": 156}"#)
    XCTAssertEqual(decision.key, "v11")
    XCTAssertEqual(decision.record, "v11")
  }

  /// A key pinned by hand (a restore of cookies from before the update) is used as it is: no scan, nothing recorded.
  func testAPinnedKeyIsUsedWithoutAScan() throws {
    try cookies("Default/Network/Cookies", ["v11"])
    var scanned = false
    let pinned = Data(#"{"chromiumMajor": 158, "cookieKey": "v10", "cookieKeyPinned": true}"#.utf8)
    let decision = CookieKeyChoice.decide(markerData: pinned) {
      scanned = true
      return CookieKeyChoice.scan(engineRoot: self.root)
    }
    XCTAssertEqual(decision.key, "v10", "pinned off even with a v11 database there")
    XCTAssertTrue(decision.protectionOff)
    XCTAssertNil(decision.record)
    XCTAssertEqual(decision.reason, "pinned")  // the launch log: "Dew: cookie key v10 (pinned)"
    XCTAssertFalse(scanned)
    // Not pinned (false, or a key this build doesn't know): the usual rule.
    XCTAssertEqual(choice(marker: #"{"chromiumMajor": 158, "cookieKey": "v10", "cookieKeyPinned": false}"#).key, "v11")
    XCTAssertEqual(choice(marker: #"{"chromiumMajor": 158, "cookieKey": "v9", "cookieKeyPinned": true}"#).key, "v11")
  }

  /// What the marker settles without a scan, and what it leaves to one.
  func testWhatTheMarkerSettles() throws {
    try cookies("Default/Network/Cookies", ["v10"])
    // Recorded on is still read: the marker covers the whole data root, and this engine root may be another one (an
    // earlier launch without account data recorded v11 from <data>/Chromium; Accounts/Chromium holds only v10).
    var decision = choice(marker: #"{"chromiumMajor": 158, "cookieKey": "v11"}"#)
    XCTAssertEqual(decision.key, "v10")
    XCTAssertEqual(decision.record, "v10")
    // A key this build doesn't know: on, no scan, and the file's value stays.
    var scanned = false
    decision = CookieKeyChoice.decide(markerData: Data(#"{"chromiumMajor": 158, "cookieKey": "v12"}"#.utf8)) {
      scanned = true
      return .noV11(unreadable: [])
    }
    XCTAssertFalse(scanned)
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

  /// Data a 158 Dew without this choice ran (0.0.102 to 0.0.105, the protection on) is read too: a v11 row anywhere
  /// keeps it on (a real layout: the main profile v11, workspaces not opened since still v10); none at all, every
  /// database read, turns it off and keeps the v10 ones; a database that can't be read might hold v11 there: on, and
  /// nothing recorded, so the next launch reads it again.
  func testDataA158DewRanIsReadToo() throws {
    let ran158 = #"{"chromiumMajor": 158, "chromiumVersion": "158.0.8127.18"}"#
    try cookies("A.Isolated-1/Cookies", ["v10", "v10"])
    var decision = choice(marker: ran158)
    XCTAssertEqual(decision.key, "v10", "158 ran, but no v11 cookie anywhere")
    XCTAssertEqual(decision.record, "v10")
    let bad = root.appendingPathComponent("A.Isolated-2/Cookies")
    try FileManager.default.createDirectory(at: bad.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("not a database, just some bytes that are long enough".utf8).write(to: bad)
    decision = choice(marker: ran158)
    XCTAssertEqual(decision.key, "v11", "an unreadable database might hold v11 where 158 ran")
    XCTAssertNil(decision.record)
    XCTAssertEqual(choice(marker: #"{"chromiumMajor": 156}"#).key, "v10", "where it never ran, it adds nothing")
    try FileManager.default.removeItem(at: bad)
    try cookies("A/Cookies", ["v11", "v11"])  // a real layout: the main profile v11, no Network/ folder
    decision = choice(marker: ran158)
    XCTAssertEqual(decision.key, "v11", "mixed: on")
    XCTAssertEqual(decision.record, "v11")
  }

  /// An engine root, or a profile folder, that is there but can't be listed is unreadable, not empty: a database in
  /// it would be hidden.
  func testWhatCantBeListedIsNotEmpty() throws {
    try cookies("A/Cookies", ["v11"])
    try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: root.path)
    XCTAssertEqual(CookieKeyChoice.cookieDatabases(in: root).found, [])
    XCTAssertFalse(CookieKeyChoice.cookieDatabases(in: root).unreadable.isEmpty)
    XCTAssertEqual(choice(marker: #"{"chromiumMajor": 158}"#).key, "v11")
    let missing = CookieKeyChoice.cookieDatabases(in: root.appendingPathComponent("missing"))
    XCTAssertTrue(missing.found.isEmpty && missing.unreadable.isEmpty)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)

    try FileManager.default.removeItem(at: root.appendingPathComponent("A"))
    try cookies("B/Cookies", ["v10"])
    try cookies("A.Isolated-9/Network/Cookies", ["v11"])
    let folder = root.appendingPathComponent("A.Isolated-9")
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.path)  // no search
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
    XCTAssertEqual(CookieKeyChoice.cookieDatabases(in: root).found, ["B/Cookies"])
    // macOS's FileManager can't list a folder it can't search, so that folder itself is unreadable.
    let hidden = CookieKeyChoice.cookieDatabases(in: root).unreadable
    XCTAssertEqual(hidden.count, 1)
    XCTAssertTrue(hidden.first?.hasPrefix("A.Isolated-9/") == true, "\(hidden)")
    var decision = choice(marker: #"{"chromiumMajor": 158}"#)
    XCTAssertEqual(decision.key, "v11", "a 158 Dew ran it: the hidden folder might hold v11")
    XCTAssertNil(decision.record)
    decision = choice(marker: #"{"chromiumMajor": 156}"#)
    XCTAssertEqual(decision.key, "v10", "no 158 Dew ran it: adds nothing")
  }

  /// Two launches of this build: what the first records (`markBeforeStart`) gives the second the same choice, so its
  /// own write never reads as "a 158 Dew without this choice ran it".
  func testTheNextLaunchKeepsTheChoice() throws {
    let dataRoot = root.appendingPathComponent("data")
    try FileManager.default.createDirectory(at: dataRoot, withIntermediateDirectories: true)
    try Data(#"{"chromiumMajor": 156}"#.utf8).write(to: EngineDataMarker.url(in: dataRoot))
    try cookies("A/Cookies", ["v10"])
    for launch in 1...2 {
      let decision = CookieKeyChoice.decide(markerData: EngineDataMarker.read(in: dataRoot), engineRoot: "Accounts/Chromium") {
        CookieKeyChoice.scan(engineRoot: root)
      }
      XCTAssertEqual(decision.key, "v10", "launch \(launch)")
      _ = EngineDataMarker(chromiumMajor: 158, cookieKey: decision.record, cookieKeyRoot: decision.root).markBeforeStart(in: dataRoot)
      let marker = EngineDataMarker.read(in: dataRoot).flatMap(EngineDataMarker.parse)
      XCTAssertEqual(marker?.cookieKey, "v10", "launch \(launch)")
      XCTAssertEqual(marker?.cookieKeyRoot, "Accounts/Chromium", "launch \(launch)")
    }
  }

  /// A recorded key describes the engine root it was chosen for. Another engine root under the same data root (with
  /// or without account data) gets nothing from it: there a 158 marker means a Dew with the protection on may have run
  /// it, so a database that can't be read keeps it on.
  func testARecordedKeyIsOnlyForItsEngineRoot() throws {
    try cookies("A/Cookies", ["v10"])
    let bad = root.appendingPathComponent("A.Isolated-1/Cookies")
    try FileManager.default.createDirectory(at: bad.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("not a database, just some bytes that are long enough".utf8).write(to: bad)
    let marker = Data(#"{"chromiumMajor": 158, "cookieKey": "v10", "cookieKeyRoot": "Chromium"}"#.utf8)
    let scan = { CookieKeyChoice.scan(engineRoot: self.root) }
    XCTAssertEqual(CookieKeyChoice.decide(markerData: marker, engineRoot: "Chromium", scan: scan).key, "v10", "its own root")
    let other = CookieKeyChoice.decide(markerData: marker, engineRoot: "Accounts/Chromium", scan: scan)
    XCTAssertEqual(other.key, "v11", "another root: the v10 record says nothing there")
    XCTAssertNil(other.record)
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
    // The choice wins over what the launch passed: on takes the feature out of a passed --disable-features (a
    // workaround kept from before would delete the v11 cookies), off takes it out of --enable-features.
    let workaround: [String: String?] = ["disable-features": "AsyncDns,KeychainKeyProviderUserDataDirProtection"]
    XCTAssertEqual(CookieKeyChoice.applying(on, to: workaround)["disable-features"], .some("AsyncDns"))
    XCTAssertNil(CookieKeyChoice.applying(on, to: ["disable-features": "KeychainKeyProviderUserDataDirProtection"])["disable-features"])
    let enabled = CookieKeyChoice.applying(off, to: ["enable-features": "KeychainKeyProviderUserDataDirProtection,WebMCP"])
    XCTAssertEqual(enabled["enable-features"], .some("WebMCP"))
    XCTAssertEqual(enabled["disable-features"], .some("KeychainKeyProviderUserDataDirProtection"))
    // A starred entry ("use the default", on) or one with a trial or params would win over the plain one off adds.
    let starred = CookieKeyChoice.applying(off, to: [
      "disable-features": "*KeychainKeyProviderUserDataDirProtection,AsyncDns",
      "enable-features": "KeychainKeyProviderUserDataDirProtection<Trial",
    ])
    XCTAssertEqual(starred["disable-features"], .some("AsyncDns,KeychainKeyProviderUserDataDirProtection"))
    XCTAssertNil(starred["enable-features"])
    // Any spelling of the switch Chromium reads (it strips the leading dashes).
    let dashed = CookieKeyChoice.applying(on, to: ["-disable-features": "KeychainKeyProviderUserDataDirProtection:x/1,A"])
    XCTAssertEqual(dashed["-disable-features"], .some("A"))
    // Spaces and newlines around an entry, as the engine's merge trims them.
    let wrapped = CookieKeyChoice.applying(on, to: ["disable-features": "A,\n KeychainKeyProviderUserDataDirProtection \n"])
    XCTAssertEqual(wrapped["disable-features"], .some("A"))
    // Any other switch naming the feature is dropped whole; one that doesn't is left as it is.
    let trials = CookieKeyChoice.applying(on, to: [
      "force-fieldtrial-params": "T.G:KeychainKeyProviderUserDataDirProtection/1",
      "force-fieldtrials": "T/G",
      "--KeychainKeyProviderUserDataDirProtection": nil,
    ])
    XCTAssertEqual(trials, ["force-fieldtrials": "T/G"])
  }
}
