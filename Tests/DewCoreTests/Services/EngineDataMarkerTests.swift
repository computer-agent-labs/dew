import XCTest
@testable import DewCore

/// The newer-engine data guard's decision (`EngineDataMarker`): only a readable marker from a newer Chromium refuses.
final class EngineDataMarkerTests: XCTestCase {
  private func data(_ json: String) -> Data { Data(json.utf8) }

  func testANewerEngineMarkerRefuses() {
    XCTAssertEqual(EngineDataMarker.decide(markerData: data(#"{"chromiumMajor": 158}"#), engineMajor: 156),
                   .refuse(dataMajor: 158, engineMajor: 156))
  }

  func testTheSameOrAnOlderEngineMarkerStarts() {
    XCTAssertEqual(EngineDataMarker.decide(markerData: data(#"{"chromiumMajor": 156}"#), engineMajor: 156), .start)
    XCTAssertEqual(EngineDataMarker.decide(markerData: data(#"{"chromiumMajor": 154}"#), engineMajor: 156), .start)
  }

  func testNoMarkerStarts() {
    XCTAssertEqual(EngineDataMarker.decide(markerData: nil, engineMajor: 156), .start)
  }

  func testAnUnreadableMarkerStarts() {
    for bad in ["", "not json", "[]", "{}", #"{"chromiumMajor": "158"}"#, #"{"chromiumMajor": 0}"#,
                #"{"chromiumMajor": -3}"#, #"{"chromiumMajor": 158.5}"#, #"{"chromiumMajor": null}"#, "{\"chromiumMajor\": 15"] {
      XCTAssertEqual(EngineDataMarker.decide(markerData: data(bad), engineMajor: 156), .start, bad)
    }
  }

  func testAnUnknownEngineMajorNeverRefuses() {
    XCTAssertEqual(EngineDataMarker.decide(markerData: data(#"{"chromiumMajor": 158}"#), engineMajor: 0), .start)
  }

  /// Someone's own Dew checks unless the run is unattended; other bundle ids don't, unless asked to (`--engine-data-guard`).
  func testOnlyOwnDewChecksUnlessForced() {
    XCTAssertTrue(EngineDataMarker.guardApplies(productionIdentity: true, automated: false, forced: false))
    XCTAssertFalse(EngineDataMarker.guardApplies(productionIdentity: true, automated: true, forced: false))
    XCTAssertFalse(EngineDataMarker.guardApplies(productionIdentity: false, automated: false, forced: false))
    XCTAssertFalse(EngineDataMarker.guardApplies(productionIdentity: false, automated: true, forced: false))
    XCTAssertTrue(EngineDataMarker.guardApplies(productionIdentity: false, automated: false, forced: true))
  }

  /// Sparkle replaces a copy in place except a translocated one or one on the disk image.
  func testWhereSparkleCanUpdate() {
    XCTAssertTrue(EngineDataMarker.canUpdateInPlace(appPath: "/Applications/Dew.app", onReadOnlyVolume: false))
    XCTAssertFalse(EngineDataMarker.canUpdateInPlace(appPath: "/Volumes/Dew/Dew.app", onReadOnlyVolume: true))
    XCTAssertFalse(EngineDataMarker.canUpdateInPlace(
      appPath: "/private/var/folders/xy/abc/T/AppTranslocation/1234-5678/d/Dew.app", onReadOnlyVolume: true))
    XCTAssertFalse(EngineDataMarker.canUpdateInPlace(
      appPath: "/private/var/folders/xy/abc/T/AppTranslocation/1234-5678/d/Dew.app", onReadOnlyVolume: false))
  }

  /// The disk image is where the publisher puts it (`download/Dew.dmg`), beside the root feed: a channel's feed looks
  /// one folder up.
  func testDownloadIsBesideTheFeed() {
    XCTAssertEqual(EngineDataMarker.downloadURL(feedURL: URL(string: "https://updates.example.com/appcast.xml")!),
                   URL(string: "https://updates.example.com/download/Dew.dmg"))
    XCTAssertEqual(EngineDataMarker.downloadURL(feedURL: URL(string: "https://example.com/dew/appcast.xml")!),
                   URL(string: "https://example.com/dew/download/Dew.dmg"))
    for channel in ["stable", "beta"] {
      XCTAssertEqual(EngineDataMarker.downloadURL(feedURL: URL(string: "https://updates.example.com/\(channel)/appcast.xml")!),
                     URL(string: "https://updates.example.com/download/Dew.dmg"), channel)
    }
    XCTAssertNil(EngineDataMarker.downloadURL(feedURL: URL(fileURLWithPath: "/tmp/appcast.xml")))
  }

  /// A higher major refuses whatever the rest of the version says; a marker from a later 156 doesn't.
  func testOnlyTheMajorDecides() {
    XCTAssertEqual(EngineDataMarker.decide(markerData: data(#"{"chromiumMajor": 156, "chromiumVersion": "156.9.9999.1"}"#),
                                           engineMajor: 156), .start)
    XCTAssertEqual(EngineDataMarker.decide(markerData: data(#"{"chromiumMajor": 157, "chromiumVersion": "157.0.1.0"}"#),
                                           engineMajor: 156), .refuse(dataMajor: 157, engineMajor: 156))
  }

  /// A newer Dew may add fields: the major still decides.
  func testUnknownFieldsAreIgnored() {
    let json = #"{"chromiumMajor": 160, "chromiumVersion": "160.0.1.2", "appBuild": 99, "somethingNew": [1, 2]}"#
    XCTAssertEqual(EngineDataMarker.parse(data(json)), EngineDataMarker(chromiumMajor: 160, chromiumVersion: "160.0.1.2", appBuild: 99))
    XCTAssertEqual(EngineDataMarker.decide(markerData: data(json), engineMajor: 158), .refuse(dataMajor: 160, engineMajor: 158))
  }

  /// The cookie key (`CookieKeyChoice`) is one more field: builds before it read the file as they always did, and a
  /// value this build doesn't know never makes the marker unreadable (the guard would then pass anything).
  func testTheCookieKeyFieldReadsBothWays() throws {
    struct BeforeTheCookieKey: Decodable { var chromiumMajor: Int; var chromiumVersion: String?; var appBuild: Int? }
    let written = EngineDataMarker(chromiumMajor: 158, chromiumVersion: "158.0.8127.18", appBuild: 130, cookieKey: "v10")
    let old = try JSONDecoder().decode(BeforeTheCookieKey.self, from: written.encoded())
    XCTAssertEqual(old.chromiumMajor, 158)
    XCTAssertEqual(old.chromiumVersion, "158.0.8127.18")
    XCTAssertEqual(EngineDataMarker.parse(written.encoded()), written)
    XCTAssertEqual(EngineDataMarker.parse(data(#"{"chromiumMajor": 159, "cookieKey": "v12", "later": true}"#)),
                   EngineDataMarker(chromiumMajor: 159, cookieKey: "v12"))
    XCTAssertEqual(EngineDataMarker.decide(markerData: data(#"{"chromiumMajor": 159, "cookieKey": "v12"}"#), engineMajor: 158),
                   .refuse(dataMajor: 159, engineMajor: 158))
    // A hand edit of the wrong type is no value, not an unreadable file (which would pass the guard).
    let mistyped = data(#"{"chromiumMajor": 159, "cookieKey": 10, "cookieKeyPinned": [true]}"#)
    XCTAssertEqual(EngineDataMarker.parse(mistyped), EngineDataMarker(chromiumMajor: 159))
    // A pin typed as "true" or 1 is still a pin.
    for pin in [#""true""#, "1", "true"] {
      XCTAssertEqual(EngineDataMarker.parse(data(#"{"chromiumMajor": 158, "cookieKey": "v10", "cookieKeyPinned": \#(pin)}"#)),
                     EngineDataMarker(chromiumMajor: 158, cookieKey: "v10", cookieKeyPinned: true), pin)
    }
    XCTAssertEqual(EngineDataMarker.decide(markerData: mistyped, engineMajor: 158), .refuse(dataMajor: 159, engineMajor: 158))
  }

  /// The write before the start records this launch's cookie key next to the major: on a marker of the same major
  /// without it, and kept when a later Dew that chooses none raises the major.
  func testTheWriteBeforeStartRecordsAndKeepsTheCookieKey() throws {
    let root = tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let marked = { EngineDataMarker.read(in: root).flatMap(EngineDataMarker.parse) }
    try data(#"{"chromiumMajor": 158, "chromiumVersion": "158.0.8127.18"}"#).write(to: EngineDataMarker.url(in: root))
    XCTAssertEqual(EngineDataMarker(chromiumMajor: 158, chromiumVersion: "158.0.8127.10", appBuild: 120, cookieKey: "v11")
      .markBeforeStart(in: root), .raised)
    XCTAssertEqual(marked(), EngineDataMarker(chromiumMajor: 158, chromiumVersion: "158.0.8127.18", cookieKey: "v11"),
                   "only the key changes at the same major")
    XCTAssertEqual(EngineDataMarker(chromiumMajor: 158, cookieKey: "v11").markBeforeStart(in: root), .unchanged)
    XCTAssertEqual(EngineDataMarker(chromiumMajor: 158).markBeforeStart(in: root), .unchanged)  // none chosen: kept
    XCTAssertEqual(marked()?.cookieKey, "v11")

    try data(#"{"chromiumMajor": 156, "cookieKey": "v10", "cookieKeyPinned": true}"#).write(to: EngineDataMarker.url(in: root))
    XCTAssertEqual(EngineDataMarker(chromiumMajor: 159).markBeforeStart(in: root), .raised)
    XCTAssertEqual(marked(), EngineDataMarker(chromiumMajor: 159, cookieKey: "v10", cookieKeyPinned: true))
    // The engine root a key was chosen for goes with it.
    XCTAssertEqual(EngineDataMarker(chromiumMajor: 159, cookieKey: "v11", cookieKeyRoot: "Accounts/Chromium")
      .markBeforeStart(in: root), .raised)
    XCTAssertEqual(EngineDataMarker(chromiumMajor: 160).markBeforeStart(in: root), .raised)
    XCTAssertEqual(marked(), EngineDataMarker(chromiumMajor: 160, cookieKey: "v11", cookieKeyRoot: "Accounts/Chromium"),
                   "the pin went with the v10 it was set on")
    // A newer major is still never written over, whatever the key.
    XCTAssertEqual(EngineDataMarker(chromiumMajor: 158, cookieKey: "v10").markBeforeStart(in: root), .unchanged)
    XCTAssertEqual(marked(), EngineDataMarker(chromiumMajor: 160, cookieKey: "v11", cookieKeyRoot: "Accounts/Chromium"))
    // A pin with no key this build reads (set by hand without one, or "V10") doesn't pin the key a scan records.
    try data(#"{"chromiumMajor": 158, "cookieKey": "V10", "cookieKeyPinned": true}"#).write(to: EngineDataMarker.url(in: root))
    XCTAssertEqual(EngineDataMarker(chromiumMajor: 158, cookieKey: "v10").markBeforeStart(in: root), .raised)
    XCTAssertNil(marked()?.cookieKeyPinned)
  }

  private func tempRoot() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("EngineDataMarkerTests-\(UUID().uuidString)")
  }

  /// Before the engine starts the marker only goes up: none, an unreadable one or an older major is written over; the
  /// same or a newer major is left exactly as it is.
  func testTheWriteBeforeStartOnlyRaisesTheMajor() throws {
    let root = tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = EngineDataMarker(chromiumMajor: 156, chromiumVersion: "156.0.8078.80", appBuild: 42)
    XCTAssertEqual(marker.markBeforeStart(in: root), .raised)  // no file (and no folder) yet
    XCTAssertEqual(EngineDataMarker.read(in: root).flatMap(EngineDataMarker.parse), marker)
    XCTAssertEqual(marker.markBeforeStart(in: root), .unchanged)

    // Over a corrupt file, and over an older engine's.
    try Data("garbage".utf8).write(to: EngineDataMarker.url(in: root))
    XCTAssertEqual(marker.markBeforeStart(in: root), .raised)
    XCTAssertEqual(EngineDataMarker.read(in: root).flatMap(EngineDataMarker.parse), marker)
    let older = Data(#"{"chromiumMajor": 154}"#.utf8)
    try older.write(to: EngineDataMarker.url(in: root))
    XCTAssertEqual(marker.markBeforeStart(in: root), .raised)
    XCTAssertEqual(EngineDataMarker.read(in: root).flatMap(EngineDataMarker.parse), marker)

    // The same major from another build, and a newer engine's: not a byte changes.
    for kept in [#"{"chromiumMajor": 156, "chromiumVersion": "156.0.8078.81", "appBuild": 41}"#, #"{"chromiumMajor": 158}"#] {
      try Data(kept.utf8).write(to: EngineDataMarker.url(in: root))
      XCTAssertEqual(marker.markBeforeStart(in: root), .unchanged, kept)
      XCTAssertEqual(EngineDataMarker.read(in: root), Data(kept.utf8), kept)
    }
    XCTAssertEqual(EngineDataMarker.decide(markerData: EngineDataMarker.read(in: root), engineMajor: 156),
                   .refuse(dataMajor: 158, engineMajor: 156))
  }

  /// A framework that didn't load (major 0) writes nothing, not even over a missing or corrupt file.
  func testAnUnknownMajorWritesNothing() throws {
    let root = tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(EngineDataMarker(chromiumMajor: 0).markBeforeStart(in: root), .unchanged)
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("garbage".utf8).write(to: EngineDataMarker.url(in: root))
    XCTAssertEqual(EngineDataMarker(chromiumMajor: 0).markBeforeStart(in: root), .unchanged)
    XCTAssertEqual(EngineDataMarker.read(in: root), Data("garbage".utf8))
  }

  /// A raising write that fails says so (the engine must not start then), and leaves what was there.
  func testAFailedRaisingWriteStopsTheStart() throws {
    let parent = tempRoot()
    defer { try? FileManager.default.removeItem(at: parent) }
    // The data root's place is taken by a file: no folder can be made there.
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    let blocked = parent.appendingPathComponent("root")
    try Data().write(to: blocked)
    guard case .failed = EngineDataMarker(chromiumMajor: 158).markBeforeStart(in: blocked) else {
      return XCTFail("a write that can't happen must fail")
    }
    // A folder that can't be written, holding an older major: the start stops, and the old marker is still there.
    let root = parent.appendingPathComponent("read-only")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let older = Data(#"{"chromiumMajor": 156}"#.utf8)
    try older.write(to: EngineDataMarker.url(in: root))
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
    guard case .failed = EngineDataMarker(chromiumMajor: 158).markBeforeStart(in: root) else {
      return XCTFail("a raising write into a read-only folder must fail")
    }
    XCTAssertEqual(EngineDataMarker.read(in: root), older)
    // The same folder, nothing to raise: no write, so nothing fails.
    XCTAssertEqual(EngineDataMarker(chromiumMajor: 156).markBeforeStart(in: root), .unchanged)
  }

  /// A marker that is there but can't be read might hold a newer major: it is never written over, and the start stops.
  func testAMarkerThatCantBeReadIsNeverWrittenOver() throws {
    let root = tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = EngineDataMarker.url(in: root)
    let newer = Data(#"{"chromiumMajor": 160}"#.utf8)
    try newer.write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
    guard case .failed = EngineDataMarker(chromiumMajor: 158).markBeforeStart(in: root) else {
      return XCTFail("a marker that can't be read must stop the start")
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    XCTAssertEqual(EngineDataMarker.read(in: root), newer)
  }
}
