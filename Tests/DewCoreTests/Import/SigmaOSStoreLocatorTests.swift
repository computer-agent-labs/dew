import XCTest
@testable import DewCore

final class SigmaOSStoreLocatorTests: XCTestCase {
  func testCandidateAndCookiePaths() {
    let locator = SigmaOSStoreLocator(homeDirectory: URL(fileURLWithPath: "/Users/someone", isDirectory: true))
    XCTAssertEqual(locator.candidateStoreURLs().map(\.path), [
      "/Users/someone/Library/Containers/com.sigmaos.sigmaos.macos/Data/Library/Application Support/SigmaOS/Model.sqlite",
      "/Users/someone/Library/Containers/com.SigmaOS.SigmaOS/Data/Library/Application Support/SigmaOS/Model.sqlite",
    ])
    let data = SigmaOSStoreLocator.containerDataDirectory(forStoreURL: locator.candidateStoreURLs()[0])
    XCTAssertEqual(data.path, "/Users/someone/Library/Containers/com.sigmaos.sigmaos.macos/Data")

    let user = sigmaOSTestUUID(1)
    let workspace = sigmaOSTestUUID(2)
    XCTAssertEqual(
      SigmaOSStoreLocator.defaultCookieFileURL(containerDataDirectory: data, userID: user).path,
      "\(data.path)/Documents/DataStores/\(user.uuidString)/WebsiteData/cookies.cookies"
    )
    XCTAssertEqual(
      SigmaOSStoreLocator.workspaceCookieFileURL(containerDataDirectory: data, userID: user, workspaceID: workspace).path,
      "\(data.path)/Documents/DataStores/\(user.uuidString)/\(workspace.uuidString)/WebsiteData/cookies.cookies"
    )
  }

  /// The folder the Authorize panel asks for: the container `Data` that holds a store (release first), else the first
  /// container there, else none.
  func testDataDirectoryToRead() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("sigmaos-locator-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: home) }
    let locator = SigmaOSStoreLocator(homeDirectory: home)
    let release = locator.containerDataDirectory(bundleID: SigmaOSStoreLocator.releaseBundleID)
    let debug = locator.containerDataDirectory(bundleID: SigmaOSStoreLocator.debugBundleID)
    XCTAssertNil(locator.dataDirectoryToRead(), "no SigmaOS here")
    try fm.createDirectory(at: debug, withIntermediateDirectories: true)
    try fm.createDirectory(at: release, withIntermediateDirectories: true)
    XCTAssertEqual(locator.dataDirectoryToRead()?.path, release.path, "no store yet: the release container (its sign-in)")
    let debugStore = locator.candidateStoreURLs()[1]
    try fm.createDirectory(at: debugStore.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: debugStore)
    XCTAssertEqual(locator.dataDirectoryToRead()?.path, debug.path, "the one holding a store")
    let releaseStore = locator.candidateStoreURLs()[0]
    try fm.createDirectory(at: releaseStore.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: releaseStore)
    XCTAssertEqual(locator.dataDirectoryToRead()?.path, release.path, "release first")
  }

  /// The copy must include the WAL: in WAL mode recent changes live only there until a checkpoint.
  func testCopyIncludesWALAndIsReadable() throws {
    let fixture = try SigmaOSStoreFixture(walMode: true)
    try fixture.addUser(pk: 1, userID: sigmaOSTestUUID(1))
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "Only in WAL", user: 1, order: 1)
    let walPath = fixture.storeURL.path + "-wal"
    XCTAssertTrue(FileManager.default.fileExists(atPath: walPath))
    let originalSize = try FileManager.default.attributesOfItem(atPath: fixture.storeURL.path)[.size] as? Int

    let locator = SigmaOSStoreLocator()
    let copy = try locator.copyToTemporaryDirectory(fixture.storeURL)
    XCTAssertNotEqual(copy.deletingLastPathComponent(), fixture.storeURL.deletingLastPathComponent())
    XCTAssertEqual(copy.lastPathComponent, "Model.sqlite")
    for suffix in ["", "-wal", "-shm"] {
      XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path + suffix), "missing \(suffix)")
    }

    let snapshot = try SigmaOSStoreReader(storeURL: copy).read()
    XCTAssertEqual(snapshot.workspaces.map(\.title), ["Only in WAL"])
    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: fixture.storeURL.path)[.size] as? Int, originalSize)

    try locator.removeTemporaryCopy(copy)
    XCTAssertFalse(FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().path))
  }

  func testCopyWithoutSidecarsAndMissingSource() throws {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: sigmaOSTestUUID(1))
    fixture.close()
    let locator = SigmaOSStoreLocator()
    let copy = try locator.copyToTemporaryDirectory(fixture.storeURL)
    defer { try? locator.removeTemporaryCopy(copy) }
    XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path + "-wal"))
    XCTAssertEqual(try SigmaOSStoreReader(storeURL: copy).read().userID, sigmaOSTestUUID(1))

    let missing = fixture.directory.appendingPathComponent("nope.sqlite")
    XCTAssertThrowsError(try locator.copyToTemporaryDirectory(missing))
  }
}
