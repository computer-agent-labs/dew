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

  func testWriteRoundTripsAndSkipsAnUnchangedMarker() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("EngineDataMarkerTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = EngineDataMarker(chromiumMajor: 156, chromiumVersion: "156.0.8078.80", appBuild: 42)
    XCTAssertTrue(try marker.write(in: root))  // creates the folder
    XCTAssertEqual(EngineDataMarker.read(in: root).flatMap(EngineDataMarker.parse), marker)
    XCTAssertFalse(try marker.write(in: root))
    // Over a corrupt file, and over an older or newer engine's.
    try Data("garbage".utf8).write(to: EngineDataMarker.url(in: root))
    XCTAssertTrue(try marker.write(in: root))
    XCTAssertEqual(EngineDataMarker.read(in: root).flatMap(EngineDataMarker.parse), marker)
    let newer = EngineDataMarker(chromiumMajor: 158)
    XCTAssertTrue(try newer.write(in: root))
    XCTAssertEqual(EngineDataMarker.decide(markerData: EngineDataMarker.read(in: root), engineMajor: 156),
                   .refuse(dataMajor: 158, engineMajor: 156))
  }
}
