import XCTest
@testable import DewCore

final class UnpackedExtensionsRecordTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("unpacked-record-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

  /// An import's ones become entries with their icon copied in; read back, they're the same extensions.
  func testEntriesCopyIconsAndRoundTrip() throws {
    let folder = directory.appendingPathComponent("dev/tool", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let icon = folder.appendingPathComponent("icon128.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: icon)
    let profile = UUID()
    let found = [
      ImportedExtension(id: "tool", name: "Tool", iconFile: icon, manifest: "{}", isEnabled: false, profiles: [profile], onProfiles: [],
                        folder: folder),
      ImportedExtension(id: "store", name: "Store one", manifest: "{}"),
    ]
    let store = UnpackedExtensionsStore(directory: directory.appendingPathComponent("record", isDirectory: true))
    let entries = store.entries(found, browser: "Chrome")
    XCTAssertEqual(entries.map(\.id), ["tool"], "only ones from folders")
    XCTAssertEqual(entries.first?.icon, "tool.png")
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.iconURL(entries[0]))), try Data(contentsOf: icon), "the icon copied")
    var record = UnpackedExtensionsRecord()
    record.merge(entries)
    store.save(record)
    XCTAssertEqual(store.load(), record)
    let back = entries[0].imported(iconFile: store.iconURL(entries[0]))
    XCTAssertEqual(back.folder?.path, folder.path)
    XCTAssertEqual(back.profiles, [profile])
    XCTAssertFalse(back.isEnabled)
  }

  /// A record #418's build wrote (before extensions were per profile) still reads: its entries have no profiles, so they
  /// land as they were in the other browser.
  func testARecordFromBeforeProfilesStillReads() throws {
    let json = #"{"entries":[{"id":"tool","name":"Tool","folder":"/dev/tool","browser":"Chrome","isEnabled":true,"addedByDew":false}],"openedAfterSetup":true}"#
    let record = try JSONDecoder().decode(UnpackedExtensionsRecord.self, from: Data(json.utf8))
    XCTAssertEqual(record.entries.map(\.id), ["tool"])
    XCTAssertEqual(record.entries[0].profiles, [])
    XCTAssertEqual(record.entries[0].imported(iconFile: nil).profiles, [])
  }

  /// A later import updates what it found and keeps whether Dew added it; new ones join, by name.
  func testMergeKeepsWhatDewAdded() {
    func entry(_ id: String, _ name: String, added: Bool = false) -> UnpackedExtensionsRecord.Entry {
      .init(id: id, name: name, folder: "/dev/\(id)", browser: "Chrome", manifest: nil, isEnabled: true, profiles: [], onProfiles: [],
            icon: nil, addedByDew: added)
    }
    var record = UnpackedExtensionsRecord(entries: [entry("b", "Beta", added: true)], openedAfterSetup: true)
    var moved = entry("b", "Beta 2")
    moved.folder = "/elsewhere/b"
    record.merge([moved, entry("a", "Alpha")])
    XCTAssertEqual(record.entries.map(\.name), ["Alpha", "Beta 2"])
    XCTAssertEqual(record.entries.last?.folder, "/elsewhere/b")
    XCTAssertEqual(record.entries.map(\.addedByDew), [false, true])
    XCTAssertTrue(record.openedAfterSetup)
  }

  /// What the page added is kept with the id it's installed under; one gone from Dew's list stops being Dew's.
  func testOwnershipFollowsThePageAndDewsList() {
    func entry(_ id: String) -> UnpackedExtensionsRecord.Entry {
      .init(id: id, name: id, folder: "/dev/\(id)", browser: "Chrome", manifest: nil, isEnabled: true, profiles: [], onProfiles: [], icon: nil)
    }
    var record = UnpackedExtensionsRecord(entries: [entry("a"), entry("b"), entry("c")])
    XCTAssertTrue(record.setOwned(["a": "a", "b": "other"]))
    XCTAssertEqual(record.owned, ["a": "a", "b": "other"])
    XCTAssertEqual(record.entries.map(\.dewID), ["a", "other", "c"])
    XCTAssertNil(record.entries[0].installedID, "its own id isn't repeated")
    XCTAssertFalse(record.setOwned(["a": "a", "b": "other"]), "nothing new")
    XCTAssertFalse(record.forgetOwnershipNotIn(["a", "other"]))
    XCTAssertTrue(record.forgetOwnershipNotIn(["a"]), "b's copy was uninstalled elsewhere")
    XCTAssertEqual(record.owned, ["a": "a"])
    var merged = record
    merged.merge([entry("a")])
    XCTAssertEqual(merged.owned, ["a": "a"], "a later import keeps it")
  }

  func testNothingOnDiskIsAnEmptyRecord() {
    XCTAssertEqual(UnpackedExtensionsStore(directory: directory.appendingPathComponent("none")).load(), UnpackedExtensionsRecord())
  }
}
