import XCTest
@testable import DewCore

/// Where a persistent WebKit store lives (`WebKitStoreLocation`): the group container or WebKit's own place, the
/// one-time move of an old store, what a profile's deletion clears, and the removal of a store deleted while open.
final class WebKitStoreLocationTests: XCTestCase {
  private var dir: URL!
  private let fm = FileManager.default

  override func setUpWithError() throws {
    dir = fm.temporaryDirectory.appendingPathComponent("webkit-store-location-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    try? fm.removeItem(at: dir)
  }

  private var groupRoot: URL { dir.appendingPathComponent("group/WebKit", isDirectory: true) }

  private func location(root: Bool = true) -> WebKitStoreLocation {
    WebKitStoreLocation(root: root ? groupRoot : nil,
                        identifierRoot: dir.appendingPathComponent("Library/WebKit/app/WebsiteDataStore", isDirectory: true))
  }

  /// A store folder with a cookie file reading `text`, last written `age` seconds ago.
  @discardableResult
  private func store(at folder: URL, _ text: String, age: TimeInterval) throws -> URL {
    let file = folder.appendingPathComponent("Cookies/Cookies.binarycookies")
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
    let time = Date().addingTimeInterval(-age)
    for path in [file.path, file.deletingLastPathComponent().path, folder.path] {
      try fm.setAttributes([.modificationDate: time], ofItemAtPath: path)
    }
    return folder
  }

  private func cookies(_ folder: URL) -> String? {
    (try? Data(contentsOf: folder.appendingPathComponent("Cookies/Cookies.binarycookies"))).flatMap { String(data: $0, encoding: .utf8) }
  }

  /// An identifier store's folder with a cookie file in it, as WebKit leaves one.
  @discardableResult
  private func oldStore(_ id: UUID, in location: WebKitStoreLocation) throws -> URL {
    let folder = location.identifierFolder(for: id)
    try fm.createDirectory(at: folder.appendingPathComponent("Cookies"), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: folder.appendingPathComponent("Cookies/Cookies.binarycookies"))
    return folder
  }

  // MARK: The folder choice

  func testTheGroupIsTheOneNamedForTheApp() {
    let cases: [([String], String?)] = [
      (["KCPV2SWSWP.com.dewbrowser.macos"], "KCPV2SWSWP.com.dewbrowser.macos"),
      (["TEAM.other.group", "TEAM.com.dewbrowser.macos"], "TEAM.com.dewbrowser.macos"),
      (["TEAM.com.dewbrowser.macos.dev"], nil),       // another app's group
      (["com.dewbrowser.macos"], nil),                // no team prefix
      (["Xcom.dewbrowser.macos"], nil),
      ([], nil),                                      // ad hoc: no claim
    ]
    for (claimed, group) in cases {
      XCTAssertEqual(WebKitStoreLocation.group(claimedGroups: claimed, bundleID: "com.dewbrowser.macos"), group, "\(claimed)")
    }
  }

  func testTheStoresGoInTheGroupOnlyWhenEveryStepWorks() {
    let container = dir.appendingPathComponent("container", isDirectory: true)
    func choose(folderStores: Bool = true, group: String? = "T.app", writable: Bool = true) -> (URL?, WebKitStoreLocation.Choice) {
      let pick = WebKitStoreLocation.chooseRoot(folderStores: folderStores, group: group, container: { _ in container },
                                                canWrite: { _ in writable })
      return (pick.root, pick.choice)
    }
    XCTAssertTrue(choose() == (container.appendingPathComponent("WebKit", isDirectory: true), .group("T.app")))
    XCTAssertTrue(choose(folderStores: false) == (nil, .noFolderStores), "macOS 15.0 and 15.1")
    XCTAssertTrue(choose(group: nil) == (nil, .noGroup), "an ad hoc build")
    XCTAssertTrue(choose(writable: false) == (nil, .notWritable("T.app")), "a claim macOS doesn't accept")
    let none = WebKitStoreLocation.chooseRoot(folderStores: true, group: "T.app", container: { _ in nil }, canWrite: { _ in true })
    XCTAssertTrue(none == (nil, .noContainer("T.app")))
  }

  func testTheWriteTestWritesReadsAndLeavesNothing() throws {
    let folder = dir.appendingPathComponent("new/WebKit", isDirectory: true)
    XCTAssertTrue(WebKitStoreLocation.canWrite(folder))
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [], "the test file is removed")
    let locked = dir.appendingPathComponent("locked", isDirectory: true)
    try fm.createDirectory(at: locked, withIntermediateDirectories: true)
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    XCTAssertFalse(WebKitStoreLocation.canWrite(locked))
  }

  // MARK: The move

  func testWithoutAGroupAStoreStaysAnIdentifierStore() throws {
    let location = location(root: false)
    let id = UUID()
    let old = try oldStore(id, in: location)
    XCTAssertTrue(location.place(for: id) == (.identifier(id), .none))
    XCTAssertTrue(fm.fileExists(atPath: old.path), "nothing moves")
  }

  func testAnOldStoreMovesIntoTheGroupOnce() throws {
    let location = location()
    let id = UUID()
    try oldStore(id, in: location)
    let folder = try XCTUnwrap(location.folder(for: id))
    XCTAssertEqual(folder.lastPathComponent, id.uuidString.lowercased(), "named as WebKit names an identifier store")
    XCTAssertTrue(location.place(for: id) == (.folder(folder), .moved))
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("Cookies/Cookies.binarycookies")), Data("old".utf8))
    XCTAssertFalse(fm.fileExists(atPath: location.identifierFolder(for: id).path))
    XCTAssertTrue(location.place(for: id) == (.folder(folder), .none), "the next launch has nothing to move")
  }

  func testANewStoreIsMadeInTheGroup() throws {
    let location = location()
    let id = UUID()
    XCTAssertTrue(location.place(for: id) == (.folder(try XCTUnwrap(location.folder(for: id))), .none))
  }

  func testWhenBothFoldersExistTheGroupsIsUsedAndTheOldOneLeftAlone() throws {
    let location = location()
    let id = UUID()
    let old = try oldStore(id, in: location)
    let folder = try XCTUnwrap(location.folder(for: id))
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("new".utf8).write(to: folder.appendingPathComponent("marker"))
    XCTAssertTrue(location.place(for: id) == (.folder(folder), .keptBoth))
    XCTAssertEqual(try Data(contentsOf: old.appendingPathComponent("Cookies/Cookies.binarycookies")), Data("old".utf8))
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("marker")), Data("new".utf8))
  }

  func testAStoreDeletedWhileOpenIsRemovedAtTheNextLaunchUnlessUsedAgain() throws {
    let location = location()
    let deleted = try store(at: try XCTUnwrap(location.folder(for: UUID())), "cleared", age: 60)
    let reused = try store(at: try XCTUnwrap(location.folder(for: UUID())), "used again", age: 60)
    let kept = try store(at: try XCTUnwrap(location.folder(for: UUID())), "kept", age: 60)
    WebKitStoreLocation.markDeleted(deleted)
    WebKitStoreLocation.markDeleted(reused)
    WebKitStoreLocation.unmarkDeleted(reused)
    XCTAssertEqual(location.sweepDeleted(), 1)
    XCTAssertFalse(fm.fileExists(atPath: deleted.path))
    XCTAssertEqual(cookies(reused), "used again")
    XCTAssertEqual(cookies(kept), "kept")
  }

  func testAFailedRenameUsesTheOldPlaceAndTheNextLaunchTriesAgain() throws {
    let location = location()
    let id = UUID()
    let old = try oldStore(id, in: location)
    // The group's folder can't take it this time: its parent refuses writes.
    let group = dir.appendingPathComponent("group", isDirectory: true)
    try fm.createDirectory(at: group, withIntermediateDirectories: true)
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: group.path)
    let first = location.place(for: id)
    XCTAssertEqual(first.place, .identifier(id), "this run uses the old place")
    guard case .failed = first.move else { return XCTFail("the move failed: \(first.move)") }
    XCTAssertTrue(fm.fileExists(atPath: old.appendingPathComponent("Cookies/Cookies.binarycookies").path), "its data is where it was")
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: group.path)
    XCTAssertTrue(location.place(for: id) == (.folder(try XCTUnwrap(location.folder(for: id))), .moved), "the next launch")
  }

  // MARK: Deleting a profile's store

  func testDeletionClearsWhereTheStoreIs() throws {
    let id = UUID()
    let grouped = location()
    let folder = try XCTUnwrap(grouped.folder(for: id))
    // No group: WebKit's identifier store, as before.
    XCTAssertTrue(location(root: false).deletion(for: id, made: nil) == (nil, true))
    // Nothing on disk yet: nothing to clear.
    XCTAssertTrue(grouped.deletion(for: id, made: nil) == (nil, false))
    // A folder store.
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    XCTAssertTrue(grouped.deletion(for: id, made: .folder(folder)) == (folder, false))
    XCTAssertTrue(grouped.deletion(for: id, made: nil) == (folder, false), "made in an earlier run")
    // An old store never moved (or a downgrade's) is cleared too.
    try oldStore(id, in: grouped)
    XCTAssertTrue(grouped.deletion(for: id, made: nil) == (folder, true))
    // This run's store is an identifier store (its move failed): that one, and never the group's.
    XCTAssertTrue(grouped.deletion(for: id, made: .identifier(id)) == (nil, true))
  }
}
