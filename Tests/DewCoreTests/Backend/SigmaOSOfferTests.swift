import XCTest
@testable import DewCore

/// Which SigmaOS rows setup's import step lists (`SigmaOSSources`), and the store date it goes by.
final class SigmaOSSourcesTests: XCTestCase {
  /// Which SigmaOS rows setup lists (`SigmaOSSources`): this Mac's SigmaOS alone for most, the account in its place when
  /// there's no store, both (newer first) on a barely-used Mac.
  func testSetupListsTheAccountOnlyWhereThisMacsSigmaOSLooksOlder() {
    let used = Date(timeIntervalSince1970: 1_793_600_000)
    let account = SigmaOSAccountListing(lastUsed: used, bringsLogins: true)
    let day: TimeInterval = 24 * 60 * 60
    typealias L = SigmaOSSources.Listing
    let rows: [(String, SigmaOSAccountListing?, Bool, Bool, Date?, L)] = [
      ("none", nil, true, true, used, L(local: true, account: false, accountFirst: false)),
      ("none, nothing here", nil, false, false, nil, L(local: false, account: false, accountFirst: false)),
      ("no SigmaOS here", account, false, false, nil, L(local: false, account: true, accountFirst: true)),
      ("app here, no store", account, true, false, nil, L(local: false, account: true, accountFirst: true)),
      ("store changed the same day", account, true, true, used.addingTimeInterval(-day / 2), L(local: true, account: false, accountFirst: false)),
      ("store changed after", account, true, true, used.addingTimeInterval(day), L(local: true, account: false, accountFirst: false)),
      ("account used 2 days later", account, true, true, used.addingTimeInterval(-2 * day), L(local: true, account: true, accountFirst: true)),
      ("store date unreadable", account, true, true, nil, L(local: true, account: true, accountFirst: false)),
      ("no last use", SigmaOSAccountListing(lastUsed: nil, bringsLogins: false), true, true, used, L(local: true, account: true, accountFirst: false)),
    ]
    for (name, account, listed, store, changed, expected) in rows {
      XCTAssertEqual(SigmaOSSources.listing(account: account, localListed: listed, localStore: store, localChanged: changed), expected, name)
    }
  }

  /// The store's date for that rule: the later of `Model.sqlite` and its write-ahead log, nil without a store.
  func testStoreLastChangedIsTheLaterOfTheStoreAndItsLog() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("sigmaos-date-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let locator = SigmaOSStoreLocator(homeDirectory: home)
    XCTAssertNil(locator.storeLastChanged(), "no store")
    let store = locator.candidateStoreURLs()[0]
    try FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: store)
    let old = Date(timeIntervalSince1970: 1_700_000_000), new = Date(timeIntervalSince1970: 1_790_000_000)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: store.path)
    XCTAssertEqual(locator.storeLastChanged(), old)
    let wal = URL(fileURLWithPath: store.path + "-wal")
    try Data().write(to: wal)
    try FileManager.default.setAttributes([.modificationDate: new], ofItemAtPath: wal.path)
    XCTAssertEqual(locator.storeLastChanged(), new)
  }
}
