import XCTest
@testable import DewCore

/// Dew's data format floor (`DataFormat`, `DataFormatMarker`): every
/// database migration says whether older builds can run on it, and an older build doesn't start on data a newer format
/// opened.
final class DataFormatTests: XCTestCase {
  private let fm = FileManager.default
  private var accounts: URL!

  override func setUp() {
    accounts = fm.temporaryDirectory.appendingPathComponent("data-format-\(UUID().uuidString)/Accounts", isDirectory: true)
  }

  override func tearDown() {
    try? fm.removeItem(at: accounts.deletingLastPathComponent())
  }

  /// A new migration that isn't on either list fails here: its author decides, by `DataFormat`'s rule, whether older
  /// builds can run on it, and a breaking one raises the format in the same change.
  func testEveryMigrationIsClassified() {
    let migrations = AppDatabase.migrator.migrations.map(DataFormat.Migration.app)
      + HindsightDatabase.migrator.migrations.map(DataFormat.Migration.hindsight)
    let breaking = DataFormat.changes.flatMap(\.migrations)
    for name in migrations {
      let lists = (breaking.contains(name) ? 1 : 0) + (DataFormat.safeForOlderBuilds.contains(name) ? 1 : 0)
      XCTAssertEqual(lists, 1, "\(name): add it to DataFormat.safeForOlderBuilds, or to DataFormat.changes with the next format")
    }
    let known = Set(migrations)
    for name in breaking + DataFormat.safeForOlderBuilds where !known.contains(name) {
      XCTFail("\(name) is listed in DataFormat but no migrator registers it")
    }
    XCTAssertEqual(Set(breaking).count, breaking.count, "a migration is in one change")
    XCTAssertEqual(DataFormat.current, DataFormat.changes.map(\.format).max())
    XCTAssertEqual(Set(DataFormat.changes.map(\.format)), Set(1...DataFormat.current), "formats run 1, 2, 3… with no gap")
  }

  /// A migration an earlier build applied under another id (`EarlierNames.migrationIDs`) is adopted under an id this
  /// build registers, never under one it doesn't run; its earlier id isn't registered again.
  func testAdoptedMigrationIDsAreRegistered() {
    let registered = AppDatabase.migrator.migrations
    for (digest, id) in EarlierNames.migrationIDs {
      XCTAssertTrue(registered.contains(id), "\(id) is registered")
      XCTAssertTrue(digest.count == 64 && digest.allSatisfy(\.isHexDigit), "\(id): its earlier id by its SHA-256")
      XCTAssertFalse(registered.contains { EarlierNames.matches($0, digest) }, "\(id): its earlier id isn't registered too")
    }
  }

  func testOnlyANewerReadableFormatRefuses() {
    let marker = { (json: String) in Data(json.utf8) }
    let cases: [(String, Data?, DataFormatMarker.Decision)] = [
      ("no marker: a Mac no build with the check opened", nil, .start),
      ("the same format", marker(#"{"dataFormat": 3}"#), .start),
      ("an older format", marker(#"{"dataFormat": 2}"#), .start),
      ("a newer format", marker(#"{"dataFormat": 4, "raisedByBuild": 900, "raisedByVersion": "0.0.200"}"#),
       .refuse(DataFormatMarker(dataFormat: 4, raisedByBuild: 900, raisedByVersion: "0.0.200"))),
      ("unknown fields don't matter", marker(#"{"dataFormat": 4, "newerField": [1]}"#), .refuse(DataFormatMarker(dataFormat: 4))),
      ("not JSON: unknown, the launch goes on", marker("garbage"), .start),
      ("no format", marker(#"{"raisedByBuild": 900}"#), .start),
      ("not a whole number", marker(#"{"dataFormat": 4.5}"#), .start),
      ("not positive", marker(#"{"dataFormat": -1}"#), .start),
    ]
    for (label, data, expected) in cases {
      XCTAssertEqual(DataFormatMarker.decide(markerData: data, current: 3), expected, label)
    }
  }

  func testRaisingOnlyEverRaisesAndKeepsWhatItDoesntKnow() throws {
    let file = DataFormatMarker.url(inAccounts: accounts)
    let mine = DataFormatMarker(dataFormat: 3, raisedByBuild: 812, raisedByVersion: "0.0.158", raisedByPath: "/Applications/Dew.app")
    func stored() throws -> [String: JSONValue] { try XCTUnwrap(JSONValue.decode(Data(contentsOf: file))?.object) }

    XCTAssertEqual(mine.raise(inAccounts: accounts), .raised, "no file: written, its folder made")
    XCTAssertEqual(DataFormatMarker.parse(try Data(contentsOf: file)), mine)
    XCTAssertEqual(mine.raise(inAccounts: accounts), .unchanged, "the same format: left as it is")

    try Data(#"{"dataFormat": 2, "raisedByBuild": 700, "newerField": "kept"}"#.utf8).write(to: file)
    XCTAssertEqual(mine.raise(inAccounts: accounts), .raised, "an older format: raised")
    XCTAssertEqual(try stored()["newerField"], .string("kept"), "a field this build doesn't know stays")
    XCTAssertEqual(try stored()["raisedByBuild"], .number(812), "and the build that raised it is this one")

    let newer = #"{"dataFormat": 4, "raisedByBuild": 900}"#
    try Data(newer.utf8).write(to: file)
    XCTAssertEqual(mine.raise(inAccounts: accounts), .unchanged, "a newer format: never lowered")
    XCTAssertEqual(String(data: try Data(contentsOf: file), encoding: .utf8), newer)

    try Data("garbage".utf8).write(to: file)
    XCTAssertEqual(mine.raise(inAccounts: accounts), .raised, "not a marker: set aside, then written")
    XCTAssertEqual(DataFormatMarker.parse(try Data(contentsOf: file))?.dataFormat, 3)
    let aside = try fm.contentsOfDirectory(atPath: accounts.path).filter { $0.hasPrefix("DataFormat.json.unreadable-") }
    XCTAssertEqual(aside.count, 1, "the file it couldn't read is beside it, not written over")

    try fm.removeItem(at: file)
    try fm.createDirectory(at: file, withIntermediateDirectories: true)
    guard case .failed = mine.raise(inAccounts: accounts) else {
      return XCTFail("there but unreadable: whether the data is on this format is unknown, so the launch stops")
    }
  }

  func testAnOlderCopyOffersOnlyAnotherCopyOfItsOwnAppAtLeastAsNew() {
    let id = "com.dewbrowser.macos"
    let here = "/Volumes/Dew/Dew.app"
    let newer = DataFormatMarker(dataFormat: 4, raisedByBuild: 900, raisedByPath: "/Applications/Dew.app")
    let cases: [(String, DataFormatMarker, String, String?, Int?, Bool)] = [
      ("the copy that raised it", newer, "/Applications/Dew.app", id, 900, true),
      ("replaced by a newer build since", newer, "/Applications/Dew.app", id, 950, true),
      ("replaced by an older build since: it would refuse too", newer, "/Applications/Dew.app", id, 850, false),
      ("its build can't be read", newer, "/Applications/Dew.app", id, nil, false),
      ("another app at that path", newer, "/Applications/Dew.app", "com.example.other", 900, false),
      ("no app there any more", newer, "/Applications/Dew.app", nil, nil, false),
      ("this copy itself", newer, here, id, 900, false),
      ("raised by a local build: any build of this app", DataFormatMarker(dataFormat: 4), "/Applications/Dew.app", id, 10, true),
    ]
    for (label, marker, path, bundleID, build, expected) in cases {
      XCTAssertEqual(marker.offersCopy(atPath: path, bundleID: bundleID, build: build, thisAppPath: here, thisBundleID: id),
                     expected, label)
    }
  }
}
