import XCTest
@testable import DewCore

/// Reads a real SigmaOS store if a developer copied one to `/tmp/sigmaos-store-copy/` (Model.sqlite
/// plus -wal/-shm; never the live container). Skipped otherwise. Logs counts only, never user data.
final class SigmaOSRealStoreSmokeTests: XCTestCase {
  func testRealStoreSmoke() throws {
    let source = URL(fileURLWithPath: "/tmp/sigmaos-store-copy/Model.sqlite")
    guard FileManager.default.fileExists(atPath: source.path) else {
      throw XCTSkip("No SigmaOS store copy at /tmp/sigmaos-store-copy")
    }
    // Work on a private copy so the developer's copy (and its -shm) is left untouched.
    let locator = SigmaOSStoreLocator()
    let copy = try locator.copyToTemporaryDirectory(source)
    defer { try? locator.removeTemporaryCopy(copy) }

    let started = Date()
    let snapshot = try SigmaOSStoreReader(storeURL: copy).read()
    let elapsed = Date().timeIntervalSince(started)

    var tabIDs = Set<UUID>()
    for workspace in snapshot.workspaces {
      assertSigmaOSTabInvariants(workspace)
      for tab in workspace.tabs {
        XCTAssertTrue(tabIDs.insert(tab.id).inserted, "tab id reused across workspaces")
        XCTAssertFalse(tab.url?.hasPrefix("sigmaos-history:") ?? false)
      }
      if let primary = workspace.primaryTabID { XCTAssertTrue(workspace.tabs.contains { $0.id == primary }) }
      if let secondary = workspace.secondaryTabID { XCTAssertTrue(workspace.tabs.contains { $0.id == secondary }) }
    }
    XCTAssertEqual(Set(snapshot.workspaces.map(\.id)).count, snapshot.workspaces.count)
    XCTAssertEqual(Set(snapshot.history.map(\.url)).count, snapshot.history.count)
    if let current = snapshot.currentWorkspaceID { XCTAssertTrue(snapshot.workspaces.contains { $0.id == current }) }
    let tagIDs = Set(snapshot.tags.map(\.id))
    XCTAssertTrue(snapshot.history.allSatisfy { $0.tagIDs.allSatisfy(tagIDs.contains) })
    XCTAssertEqual(snapshot.stats.tabs, tabIDs.count)
    XCTAssertEqual(try JSONDecoder().decode(SigmaOSSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)

    let s = snapshot.stats
    print("""
      SigmaOSRealStoreSmoke: storeUUID=\(snapshot.sourceStoreUUID != nil) userRows=\(s.userDataRows) \
      workspaces=\(s.workspaces) archived=\(s.archivedWorkspaces) tabs=\(s.tabs) \
      skippedNewPages=\(s.skippedFreshNewPages) unwrapped=\(s.unwrappedHistoryRestoreURLs) \
      detached=\(s.detachedChildren) flattened=\(s.flattenedChildren) reordered=\(s.reorderedChildren) \
      historyItems=\(s.historyItems)/\(s.historyItemsInStore) merged=\(s.mergedDuplicateHistoryItems) visits=\(s.visits) \
      tags=\(s.tags) pagePreferences=\(s.pagePreferences) synthesizedIDs=\(s.synthesizedIDs) \
      warnings=\(snapshot.warnings.count) elapsed=\(String(format: "%.2f", elapsed))s
      """)
  }
}
