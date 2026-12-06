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

  private let helper = String(repeating: "a", count: 32), idle = String(repeating: "b", count: 32)
  private let theme = String(repeating: "c", count: 32)

  /// A store with two workspaces (one pinned page, one Side Page, an extension on in Work) and a history item in
  /// `bundleID`'s container, with SigmaOS's extension folders: two from the store (one on nowhere), one with its update
  /// staged beside it, a theme and a folder not named by an id.
  private func placeStore(bundleID: String) throws -> URL {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: sigmaOSTestUUID(1), currentWorkspace: 10)
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "Work", user: 1, order: 1024,
                             extra: ["ZACTIVEEXTENSIONSDATA": .json([helper])])
    try fixture.addWorkspace(pk: 11, id: sigmaOSTestUUID(11), title: "Home", user: 1, order: 2048)
    try fixture.addTab(pk: 20, id: sigmaOSTestUUID(20), workspace: 10, order: 1, url: "https://a.com", extra: ["ZLOCKED": 1])
    try fixture.addTab(pk: 21, id: sigmaOSTestUUID(21), workspace: 11, order: 1, url: "https://b.com", extra: ["ZDISPLAYINSIDEVIEW": 1])
    try fixture.addHistoryItem(pk: 30, id: sigmaOSTestUUID(30), user: 1, url: "https://a.com")
    try fixture.addVisit(pk: 40, item: 30, order: 1, time: Date())
    fixture.close()
    let data = SigmaOSStoreLocator(homeDirectory: home).containerDataDirectory(bundleID: bundleID)
    let folder = data.appendingPathComponent("Library/Application Support/SigmaOS", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: fixture.storeURL, to: folder.appendingPathComponent("Model.sqlite"))
    let extensions = data.appendingPathComponent("Documents/Extensions", isDirectory: true)
    func addExtension(_ folder: String, _ manifest: [String: Any]) throws {
      let dir = extensions.appendingPathComponent(folder, isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try JSONSerialization.data(withJSONObject: manifest).write(to: dir.appendingPathComponent("manifest.json"))
    }
    try addExtension(helper, ["name": "Fixture Helper", "version": "1.0", "manifest_version": 3, "key": "MIIB"])
    try addExtension(helper + "_updated", ["name": "Fixture Helper", "version": "1.1", "manifest_version": 3])
    try addExtension(idle, ["name": "Idle", "version": "2.0", "manifest_version": 3])
    try addExtension(theme, ["name": "Dark theme", "version": "1", "manifest_version": 3, "theme": [:]])
    try addExtension("not-an-id", ["name": "Odd", "version": "1", "manifest_version": 3])
    return data
  }

  func testFoundByItsStoreCountedFromACopyAndBlockedWhenItsFolderIsKept() throws {
    let locator = BrowserImportLocator(homeDirectory: home)
    XCTAssertFalse(locator.hasData(for: .sigmaOS), "no store: nothing to bring")

    // Only the debug build's container: that's the folder read and authorized.
    let data = try placeStore(bundleID: SigmaOSStoreLocator.debugBundleID)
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
    // Its extensions for the store's installs: the store-shaped folders, with their manifests (without Chrome's `key`),
    // on when SigmaOS had them on somewhere.
    XCTAssertEqual(result.extensions.map(\.id), [helper, idle])
    XCTAssertEqual(result.extensions.map(\.name), ["Fixture Helper", "Idle"])
    XCTAssertEqual(result.extensions.map(\.isEnabled), [true, false])
    XCTAssertTrue(result.extensions.allSatisfy { $0.manifest?.contains("\"version\"") == true && $0.manifest?.contains("\"key\"") == false })
    XCTAssertEqual(result.scan.counts[.extensions], 2)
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
