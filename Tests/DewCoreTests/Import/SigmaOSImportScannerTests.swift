import XCTest
@testable import DewCore

/// SigmaOS as an import source: found by its store in either container (release first), its folder kept from Dew read
/// as blocked with nothing read, and otherwise counted from a private copy of the store.
final class SigmaOSImportScannerTests: XCTestCase {
  private var home: URL!

  override func setUpWithError() throws {
    home = FileManager.default.temporaryDirectory.appendingPathComponent("SigmaOSScan-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: home)
  }

  /// A store with two workspaces (one pinned page, one Side Page) and a history item in `bundleID`'s container.
  private func placeStore(bundleID: String) throws -> URL {
    let fixture = try LegacyStoreFixture()
    try fixture.addUser(pk: 1, userID: legacyTestUUID(1), currentWorkspace: 10)
    try fixture.addWorkspace(pk: 10, id: legacyTestUUID(10), title: "Work", user: 1, order: 1024)
    try fixture.addWorkspace(pk: 11, id: legacyTestUUID(11), title: "Home", user: 1, order: 2048)
    try fixture.addTab(pk: 20, id: legacyTestUUID(20), workspace: 10, order: 1, url: "https://a.com", extra: ["ZLOCKED": 1])
    try fixture.addTab(pk: 21, id: legacyTestUUID(21), workspace: 11, order: 1, url: "https://b.com", extra: ["ZDISPLAYINSIDEVIEW": 1])
    try fixture.addHistoryItem(pk: 30, id: legacyTestUUID(30), user: 1, url: "https://a.com")
    try fixture.addVisit(pk: 40, item: 30, order: 1, time: Date())
    fixture.close()
    let data = LegacyStoreLocator(homeDirectory: home).containerDataDirectory(bundleID: bundleID)
    let folder = data.appendingPathComponent("Library/Application Support/SigmaOS", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: fixture.storeURL, to: folder.appendingPathComponent("Model.sqlite"))
    return data
  }

  func testFoundByItsStoreCountedFromACopyAndBlockedWhenItsFolderIsKept() throws {
    let locator = BrowserImportLocator(homeDirectory: home)
    XCTAssertFalse(locator.hasData(for: .sigmaOS), "no store: nothing to bring")

    // Only the debug build's container: that's the folder read and authorized.
    let data = try placeStore(bundleID: LegacyStoreLocator.debugBundleID)
    XCTAssertTrue(locator.hasData(for: .sigmaOS))
    XCTAssertEqual(locator.dataDirectory(for: .sigmaOS).standardizedFileURL, data.standardizedFileURL)
    XCTAssertEqual(locator.refusedFolder(for: .sigmaOS), nil)

    let result = SigmaOSImportScanner(locator: locator).scan()
    XCTAssertFalse(result.scan.blocked)
    XCTAssertNotNil(result.snapshot)
    let counts = try XCTUnwrap(result.scan.sigmaOS)
    XCTAssertEqual([counts.workspaces, counts.pages, counts.pinnedPages, counts.sidePages, counts.historyItems], [2, 2, 1, 1, 1])
    XCTAssertNil(counts.signedInSites, "no cookie store")
    XCTAssertEqual(result.scan.counts[.history], 1)
    XCTAssertNil(result.scan.counts[.cookies])
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: data.appendingPathComponent("Library/Application Support/SigmaOS").path),
                   ["Model.sqlite"], "the store read from a copy, nothing left beside it")

    // Kept from Dew the way macOS keeps another app's container: there, not listable.
    try FileManager.default.setAttributes([.posixPermissions: 0o311], ofItemAtPath: data.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: data.path) }
    XCTAssertTrue(locator.hasData(for: .sigmaOS), "kept, not missing")
    XCTAssertEqual(locator.refusedFolder(for: .sigmaOS)?.standardizedFileURL, data.standardizedFileURL, "the Authorize panel's folder")
    let kept = SigmaOSImportScanner(locator: locator).scan()
    XCTAssertTrue(kept.scan.blocked)
    XCTAssertNil(kept.snapshot)
  }
}
