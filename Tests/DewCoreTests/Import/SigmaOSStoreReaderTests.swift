import XCTest
@testable import DewCore

/// Deterministic UUID for fixtures: `00000000-0000-0000-0000-<n as 12 hex digits>`.
func sigmaOSTestUUID(_ n: Int) -> UUID {
  UUID(uuidString: String(format: "00000000-0000-0000-0000-%012X", n))!
}

/// Asserts the tab-tree invariants the importer promises: unique ids, every parent precedes its children, depth ≤ 1,
/// parent in the same list, children contiguous.
func assertSigmaOSTabInvariants(_ workspace: SigmaOSWorkspace, file: StaticString = #filePath, line: UInt = #line) {
  var byID: [UUID: SigmaOSTab] = [:]
  var previous: SigmaOSTab?
  for tab in workspace.tabs {
    XCTAssertNil(byID[tab.id], "duplicate tab id", file: file, line: line)
    if let parentID = tab.parentID {
      guard let parent = byID[parentID] else {
        XCTFail("parent does not precede child", file: file, line: line)
        continue
      }
      XCTAssertNil(parent.parentID, "depth > 1", file: file, line: line)
      XCTAssertEqual(parent.list, tab.list, "parent in another list", file: file, line: line)
      let contiguous = previous?.id == parentID || previous?.parentID == parentID
      XCTAssertTrue(contiguous, "child not contiguous after its parent", file: file, line: line)
    }
    byID[tab.id] = tab
    previous = tab
  }
}

final class SigmaOSStoreReaderTests: XCTestCase {
  let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
  let userID = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!

  private func read(_ fixture: SigmaOSStoreFixture, maxHistoryItems: Int = 20_000, maxVisitsPerItem: Int = 100, preferredUserID: UUID? = nil) throws -> SigmaOSSnapshot {
    try SigmaOSStoreReader(storeURL: fixture.storeURL).read(
      maxHistoryItems: maxHistoryItems, maxVisitsPerItem: maxVisitsPerItem, preferredUserID: preferredUserID
    )
  }

  // MARK: Workspaces

  func testWorkspaceOrderArchivedAndCurrentWorkspace() throws {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: userID, currentWorkspace: 12, extra: [
      "ZPINNEDEXTENSIONSDATA": .json(["ext-pinned"]), "ZACTIVEEXTENSIONSDATA": .json(["ext-a", "ext-b"]),
    ])
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "Second", user: 1, order: 2048, extra: [
      "ZICON": "n.circle.fill", "ZICONURL": "https://icons.example/w.png", "ZISPRIVATE": 1, "ZSEPARATECOOKIES": 1,
      "ZAUTOCLOSING": 1, "ZSHOWBADGE": 1, "ZPINNEDEXTENSIONSDATA": .json(["ws-ext"]), "ZSHAREDAUTHTOKEN": "secret",
    ])
    try fixture.addWorkspace(pk: 11, id: sigmaOSTestUUID(11), title: "First", user: 1, order: 1024)
    try fixture.addWorkspace(pk: 12, id: SigmaOSWorkspace.sharedWithMeID, title: "Shared with me", user: 1, order: 4096)
    try fixture.addWorkspace(pk: 13, id: sigmaOSTestUUID(13), title: "Archived older", archivedUser: 1, archivedAt: now.addingTimeInterval(-100))
    try fixture.addWorkspace(pk: 14, id: sigmaOSTestUUID(14), title: "Archived newer", archivedUser: 1, archivedAt: now.addingTimeInterval(-10))
    try fixture.addWorkspace(pk: 15, id: sigmaOSTestUUID(15), title: "Orphan")

    let snapshot = try read(fixture)

    XCTAssertEqual(snapshot.workspaces.map(\.title), ["First", "Second", "Shared with me", "Archived newer", "Archived older"])
    XCTAssertEqual(snapshot.workspaces.map(\.isArchived), [false, false, false, true, true])
    XCTAssertEqual(snapshot.workspaces.map(\.isSharedWithMe), [false, false, true, false, false])
    XCTAssertEqual(snapshot.workspaces[3].archivedTimestamp, now.addingTimeInterval(-10))
    XCTAssertEqual(snapshot.currentWorkspaceID, SigmaOSWorkspace.sharedWithMeID)
    XCTAssertEqual(snapshot.userID, userID)
    XCTAssertEqual(snapshot.globalPinnedExtensionIDs, ["ext-pinned"])
    XCTAssertEqual(snapshot.globalActiveExtensionIDs, ["ext-a", "ext-b"])
    XCTAssertEqual(snapshot.stats.workspaces, 3)
    XCTAssertEqual(snapshot.stats.archivedWorkspaces, 2)

    let second = snapshot.workspaces[1]
    XCTAssertEqual(second.id, sigmaOSTestUUID(10))
    XCTAssertEqual(second.icon, "n.circle.fill")
    XCTAssertEqual(second.iconURL, "https://icons.example/w.png")
    XCTAssertTrue(second.isPrivate)
    XCTAssertTrue(second.separateCookies)
    XCTAssertTrue(second.autoClosing)
    XCTAssertTrue(second.showBadge)
    XCTAssertEqual(second.pinnedExtensionIDs, ["ws-ext"])
    XCTAssertEqual(second.activeExtensionIDs, [])
    XCTAssertFalse(snapshot.workspaces[0].isPrivate)
  }

  func testUserSelectionPrefersOwnerOfMostWorkspacesOrPreferredUser() throws {
    let otherUserID = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: userID, currentWorkspace: 10)
    try fixture.addUser(pk: 2, userID: otherUserID, currentWorkspace: 20)
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "Mine", user: 1, order: 1)
    try fixture.addWorkspace(pk: 20, id: sigmaOSTestUUID(20), title: "Theirs 1", user: 2, order: 1)
    try fixture.addWorkspace(pk: 21, id: sigmaOSTestUUID(21), title: "Theirs 2", user: 2, order: 2)
    try fixture.addTab(pk: 100, id: sigmaOSTestUUID(100), workspace: 10, order: 1, url: "https://mine.example/")

    let byDefault = try read(fixture)
    XCTAssertEqual(byDefault.userID, otherUserID)
    XCTAssertEqual(byDefault.workspaces.map(\.title), ["Theirs 1", "Theirs 2"])
    XCTAssertEqual(byDefault.currentWorkspaceID, sigmaOSTestUUID(20))
    XCTAssertEqual(byDefault.stats.userDataRows, 2)
    XCTAssertEqual(byDefault.stats.tabs, 0)
    XCTAssertTrue(byDefault.warnings.contains { $0.contains("UserData rows") })

    let preferred = try read(fixture, preferredUserID: userID)
    XCTAssertEqual(preferred.userID, userID)
    XCTAssertEqual(preferred.workspaces.map(\.title), ["Mine"])
    XCTAssertEqual(preferred.workspaces[0].tabs.map(\.id), [sigmaOSTestUUID(100)])
  }

  // MARK: Tabs

  func testTabOrderFieldDecodingAndActivePaneTabs() throws {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: userID, currentWorkspace: 10)
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "W", user: 1, order: 1, primaryTab: 102, secondaryTab: 103)
    try fixture.addWorkspace(pk: 11, id: sigmaOSTestUUID(11), title: "V", user: 1, order: 2, primaryTab: 110)
    try fixture.addTab(pk: 100, id: sigmaOSTestUUID(100), workspace: 10, order: 3, url: "https://c.example/")
    try fixture.addTab(pk: 101, id: sigmaOSTestUUID(101), workspace: 10, order: 1, url: "https://a.example/", extra: [
      "ZTITLE": "Engine title", "ZOVERRIDDENTITLE": "My title", "ZFAVICON": "https://a.example/favicon.ico",
      "ZLOCKED": 1, "ZLOCKEDURL": "https://a.example/home", "ZCOLLAPSECHILDREN": 1,
    ])
    try fixture.addTab(pk: 102, id: sigmaOSTestUUID(102), workspace: 10, order: 2, url: "https://b.example/")
    try fixture.addTab(pk: 103, id: sigmaOSTestUUID(103), workspace: 10, order: 4, url: "https://side.example/", extra: ["ZDISPLAYINSIDEVIEW": 1])
    try fixture.addTab(pk: 104, id: sigmaOSTestUUID(104), workspace: nil, order: 5, url: "https://nowhere.example/")
    // Workspace 11's primary tab was snoozed in SigmaOS: an ordinary page here (Dew has no snooze), and it's the shown
    // one.
    try fixture.addTab(pk: 110, id: sigmaOSTestUUID(110), workspace: 11, order: 1, url: "https://snoozed.example/", extra: [
      "ZSNOOZEDATE": .date(now.addingTimeInterval(3600)),
    ])
    try fixture.addTab(pk: 111, id: sigmaOSTestUUID(111), workspace: 11, order: 2, url: "https://v.example/", extra: ["ZPRIMARYIN": 11])

    let snapshot = try read(fixture)
    let w = snapshot.workspaces[0]
    XCTAssertEqual(w.tabs.map(\.id), [101, 102, 100, 103].map(sigmaOSTestUUID))
    let tab = w.tabs[0]
    XCTAssertEqual(tab.url, "https://a.example/")
    XCTAssertEqual(tab.title, "Engine title")
    XCTAssertEqual(tab.overriddenTitle, "My title")
    XCTAssertEqual(tab.faviconURL, "https://a.example/favicon.ico")
    XCTAssertTrue(tab.pinned)
    XCTAssertEqual(tab.pinnedURL, "https://a.example/home")
    XCTAssertTrue(tab.collapseChildren)
    XCTAssertEqual(tab.list, .primary)
    XCTAssertEqual(w.tabs[3].list, .side)
    XCTAssertEqual(w.primaryTabID, sigmaOSTestUUID(102))
    XCTAssertEqual(w.secondaryTabID, sigmaOSTestUUID(103))

    let v = snapshot.workspaces[1]
    XCTAssertEqual(v.tabs.map(\.list), [.primary, .primary], "a snoozed SigmaOS tab is an ordinary page")
    XCTAssertEqual(v.primaryTabID, sigmaOSTestUUID(110), "it can be the shown page; ZPRIMARYTAB wins over ZPRIMARYIN")
    XCTAssertEqual(snapshot.stats.tabs, 6)
  }

  func testPrimaryTabFallsBackToInverseRelationship() throws {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: userID)
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "W", user: 1, order: 1)
    try fixture.addTab(pk: 100, id: sigmaOSTestUUID(100), workspace: 10, order: 1, url: "https://a.example/")
    try fixture.addTab(pk: 101, id: sigmaOSTestUUID(101), workspace: 10, order: 2, url: "https://b.example/", extra: ["ZPRIMARYIN": 10])
    try fixture.execute("UPDATE ZWORKSPACE SET ZCURRENTIN = 1")

    let snapshot = try read(fixture)
    XCTAssertEqual(snapshot.workspaces[0].primaryTabID, sigmaOSTestUUID(101))
    XCTAssertEqual(snapshot.currentWorkspaceID, sigmaOSTestUUID(10), "falls back to Workspace.currentIn")
  }

  func testParentLinksAreFlattenedMadeContiguousAndCyclesBroken() throws {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: userID)
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "W", user: 1, order: 1)
    try fixture.addWorkspace(pk: 11, id: sigmaOSTestUUID(11), title: "Other", user: 1, order: 2)
    // Stored order: C1 (child of P, before its parent), P, X, C2 (child of P), G (child of C2), Y.
    try fixture.addTab(pk: 1, id: sigmaOSTestUUID(1), workspace: 10, order: 1, url: "https://c1.example/", parent: 2)
    try fixture.addTab(pk: 2, id: sigmaOSTestUUID(2), workspace: 10, order: 2, url: "https://p.example/")
    try fixture.addTab(pk: 3, id: sigmaOSTestUUID(3), workspace: 10, order: 3, url: "https://x.example/")
    try fixture.addTab(pk: 4, id: sigmaOSTestUUID(4), workspace: 10, order: 4, url: "https://c2.example/", parent: 2)
    try fixture.addTab(pk: 5, id: sigmaOSTestUUID(5), workspace: 10, order: 5, url: "https://g.example/", parent: 4)
    try fixture.addTab(pk: 6, id: sigmaOSTestUUID(6), workspace: 10, order: 6, url: "https://y.example/")
    // A cycle: A → B → A.
    try fixture.addTab(pk: 7, id: sigmaOSTestUUID(7), workspace: 10, order: 7, url: "https://a.example/", parent: 8)
    try fixture.addTab(pk: 8, id: sigmaOSTestUUID(8), workspace: 10, order: 8, url: "https://b.example/", parent: 7)
    // Parent in another workspace.
    try fixture.addTab(pk: 9, id: sigmaOSTestUUID(9), workspace: 10, order: 9, url: "https://z.example/", parent: 20)
    try fixture.addTab(pk: 20, id: sigmaOSTestUUID(20), workspace: 11, order: 1, url: "https://other.example/")

    let snapshot = try read(fixture)
    let tabs = snapshot.workspaces[0].tabs
    XCTAssertEqual(tabs.map(\.id), [2, 1, 4, 5, 3, 6, 8, 7, 9].map(sigmaOSTestUUID))
    XCTAssertEqual(tabs.map(\.parentID), [nil, 2, 2, 2, nil, nil, nil, 8, nil].map { $0.map(sigmaOSTestUUID) })
    XCTAssertEqual(snapshot.stats.flattenedChildren, 1)
    XCTAssertEqual(snapshot.stats.detachedChildren, 2, "one cycle link and one cross-workspace parent")
    XCTAssertEqual(snapshot.stats.reorderedChildren, 3, "C1, C2 and A moved")
    snapshot.workspaces.forEach { assertSigmaOSTabInvariants($0) }
  }

  func testChildrenInAnotherListAreDetached() throws {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: userID)
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "W", user: 1, order: 1)
    let future: SigmaOSStoreFixture.Value = .int(Int64(now.timeIntervalSinceReferenceDate) + 3600)  // integer-typed timestamp
    let past: SigmaOSStoreFixture.Value = .date(now.addingTimeInterval(-3600))
    try fixture.addTab(pk: 1, id: sigmaOSTestUUID(1), workspace: 10, order: 1, url: "https://p.example/")
    try fixture.addTab(pk: 2, id: sigmaOSTestUUID(2), workspace: 10, order: 2, url: "https://side.example/", parent: 1, extra: ["ZDISPLAYINSIDEVIEW": 1])
    try fixture.addTab(pk: 3, id: sigmaOSTestUUID(3), workspace: 10, order: 3, url: "https://snoozed.example/", parent: 1, extra: ["ZSNOOZEDATE": future])
    try fixture.addTab(pk: 4, id: sigmaOSTestUUID(4), workspace: 10, order: 4, url: "https://expired.example/", parent: 1, extra: ["ZSNOOZEDATE": past])
    try fixture.addTab(pk: 5, id: sigmaOSTestUUID(5), workspace: 10, order: 5, url: "https://shared.example/", parent: 1, extra: ["ZISSHARED": 1])
    try fixture.addTab(pk: 6, id: sigmaOSTestUUID(6), workspace: 10, order: 6, url: "https://side-parent.example/", extra: ["ZDISPLAYINSIDEVIEW": 1])
    try fixture.addTab(pk: 7, id: sigmaOSTestUUID(7), workspace: 10, order: 7, url: "https://side-child.example/", parent: 6, extra: ["ZDISPLAYINSIDEVIEW": 1])
    try fixture.addTab(pk: 8, id: sigmaOSTestUUID(8), workspace: 10, order: 8, url: "https://sz-parent.example/", extra: ["ZSNOOZEDATE": future])
    try fixture.addTab(pk: 9, id: sigmaOSTestUUID(9), workspace: 10, order: 9, url: "https://sz-child.example/", parent: 8, extra: ["ZSNOOZEDATE": future])

    let snapshot = try read(fixture)
    let tabs = snapshot.workspaces[0].tabs
    // A SigmaOS tab snoozed or not is an ordinary page: in its parent's list, so it stays its subpage.
    XCTAssertEqual(tabs.map(\.id), [1, 3, 4, 2, 5, 6, 7, 8, 9].map(sigmaOSTestUUID))
    let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
    XCTAssertEqual(byID[sigmaOSTestUUID(2)]?.list, .side)
    XCTAssertNil(byID[sigmaOSTestUUID(2)]?.parentID)
    XCTAssertEqual(byID[sigmaOSTestUUID(3)]?.list, .primary, "snoozed")
    XCTAssertEqual(byID[sigmaOSTestUUID(3)]?.parentID, sigmaOSTestUUID(1))
    XCTAssertEqual(byID[sigmaOSTestUUID(4)]?.list, .primary, "expired snooze")
    XCTAssertEqual(byID[sigmaOSTestUUID(4)]?.parentID, sigmaOSTestUUID(1))
    XCTAssertEqual(byID[sigmaOSTestUUID(5)]?.list, .shared)
    XCTAssertNil(byID[sigmaOSTestUUID(5)]?.parentID)
    XCTAssertEqual(byID[sigmaOSTestUUID(7)]?.parentID, sigmaOSTestUUID(6))
    XCTAssertEqual(byID[sigmaOSTestUUID(9)]?.parentID, sigmaOSTestUUID(8))
    XCTAssertEqual(snapshot.stats.detachedChildren, 2, "the Side and the shared one; the snoozed one stays a subpage")
    assertSigmaOSTabInvariants(snapshot.workspaces[0])
  }

  func testFreshNewPagesAreSkippedButReportPagesKept() throws {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: userID)
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "W", user: 1, order: 1, primaryTab: 1)
    try fixture.addTab(pk: 1, id: sigmaOSTestUUID(1), workspace: 10, order: 1, url: "sigma://newpage")
    try fixture.addTab(pk: 2, id: sigmaOSTestUUID(2), workspace: 10, order: 2, url: "https://child.example/", parent: 1)
    try fixture.addTab(pk: 3, id: sigmaOSTestUUID(3), workspace: 10, order: 3, url: "sigma://newpage?id=1", extra: ["ZREPORTDATA": .blob(Data("{}".utf8))])

    let snapshot = try read(fixture)
    let tabs = snapshot.workspaces[0].tabs
    XCTAssertEqual(tabs.map(\.id), [sigmaOSTestUUID(2), sigmaOSTestUUID(3)])
    XCTAssertEqual(tabs[1].url, "dew://newpage", "a kept New Page is Dew's, without SigmaOS's query")
    XCTAssertNil(tabs[0].parentID, "children of a skipped page are orphaned to the root")
    XCTAssertNil(snapshot.workspaces[0].primaryTabID)
    XCTAssertEqual(snapshot.stats.skippedFreshNewPages, 1)
    XCTAssertEqual(snapshot.stats.detachedChildren, 1)
  }

  func testHistoryRestoreURLsAreUnwrapped() throws {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: userID)
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "W", user: 1, order: 1)
    try fixture.addTab(pk: 1, id: sigmaOSTestUUID(1), workspace: 10, order: 1,
                       url: "sigmaos-history://restore?urls=https%3A%2F%2Fa.example%2F&urls=https%3A%2F%2Fb.example%2Fp%3Fq%3D1&titles=A&titles=B&current=1")
    try fixture.addTab(pk: 2, id: sigmaOSTestUUID(2), workspace: 10, order: 2, url: "sigmaos-history://restore?url=https%3A%2F%2Fc.example%2F")
    try fixture.addTab(pk: 3, id: sigmaOSTestUUID(3), workspace: 10, order: 3, url: "sigmaos-history://restore?current=0")

    let snapshot = try read(fixture)
    XCTAssertEqual(snapshot.workspaces[0].tabs.map(\.url), ["https://b.example/p?q=1", "https://c.example/"])
    XCTAssertEqual(snapshot.stats.unwrappedHistoryRestoreURLs, 2)
    XCTAssertEqual(snapshot.stats.skippedUnresolvableTabs, 1)
  }

  func testSynthesizedIDsAreDeterministicAndUnique() throws {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: userID)
    try fixture.addWorkspace(pk: 10, id: nil, title: "No id", user: 1, order: 1)
    try fixture.addTab(pk: 1, id: nil, workspace: 10, order: 1, url: "https://a.example/")
    try fixture.addTab(pk: 2, id: sigmaOSTestUUID(7), workspace: 10, order: 2, url: "https://b.example/")
    try fixture.addTab(pk: 3, id: sigmaOSTestUUID(7), workspace: 10, order: 3, url: "https://c.example/")

    let first = try read(fixture)
    let second = try read(fixture)
    XCTAssertEqual(first, second, "re-reading yields identical ids (idempotent import)")
    let tabs = first.workspaces[0].tabs
    XCTAssertEqual(Set(tabs.map(\.id)).count, 3)
    XCTAssertEqual(tabs[1].id, sigmaOSTestUUID(7))
    XCTAssertNotEqual(tabs[2].id, sigmaOSTestUUID(7))
    XCTAssertEqual(first.stats.synthesizedIDs, 3)
    // Derived from the store's UUID, the entity and its `Z_PK`: pinned, since a change would bring such rows in again.
    XCTAssertEqual(first.workspaces[0].id, UUID(uuidString: "CC4745C2-6C4D-5C23-9F62-8399C3626B47"))
    XCTAssertEqual(tabs[0].id, UUID(uuidString: "7923829D-4418-583A-A958-3E93F8D16799"))
  }

  // MARK: History, tags, preferences

  func testHistoryCapScoresVisitsTagsAndDuplicateURLs() throws {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: userID)
    try fixture.insert("ZTAG", ["Z_PK": 1, "ZID": .uuid(sigmaOSTestUUID(501)), "ZNAME": "Read later", "ZCOLOR": "red", "ZUSERDATA": 1, "Z_FOK_USERDATA": 2048])
    try fixture.insert("ZTAG", ["Z_PK": 2, "ZID": .uuid(sigmaOSTestUUID(502)), "ZNAME": "Work", "ZCOLOR": "blue", "ZUSERDATA": 1, "Z_FOK_USERDATA": 1024])

    try fixture.addHistoryItem(pk: 1, id: sigmaOSTestUUID(301), user: 1, url: "https://h1.example/", score: 12, extra: ["ZOVERRIDDENTITLE": "H1", "ZFAVICON": "https://h1.example/f.ico"])
    try fixture.addVisit(pk: 1, item: 1, order: 1, time: now.addingTimeInterval(-30), title: "v1")
    try fixture.addVisit(pk: 2, item: 1, order: 2, time: now.addingTimeInterval(-20), title: "v2")
    try fixture.addVisit(pk: 3, item: 1, order: 3, time: now.addingTimeInterval(-10), title: "v3")
    try fixture.addHistoryItem(pk: 2, id: sigmaOSTestUUID(302), user: 1, url: "https://h2.example/")
    try fixture.addVisit(pk: 4, item: 2, order: 1, time: now.addingTimeInterval(-1000))
    try fixture.addHistoryItem(pk: 3, id: sigmaOSTestUUID(303), user: 1, url: "https://h3.example/", score: 999)
    try fixture.addVisit(pk: 5, item: 3, order: 1, time: now.addingTimeInterval(-6))
    try fixture.addVisit(pk: 6, item: 3, order: 2, time: now.addingTimeInterval(-5))
    try fixture.addHistoryItem(pk: 4, id: sigmaOSTestUUID(304), user: 1, url: "https://bookmark.example/", score: 0)
    try fixture.addHistoryItem(pk: 5, id: sigmaOSTestUUID(305), user: 1, url: "https://tagged.example/")
    try fixture.addVisit(pk: 7, item: 5, order: 1, time: now.addingTimeInterval(-100_000))
    try fixture.insert("Z_3TAGS", ["Z_3HISTORYITEMS": 5, "Z_9TAGS": 1, "Z_FOK_9TAGS": 1])
    try fixture.insert("Z_3TAGS", ["Z_3HISTORYITEMS": 5, "Z_9TAGS": 2, "Z_FOK_9TAGS": 2])
    try fixture.addHistoryItem(pk: 6, id: sigmaOSTestUUID(306), user: nil, url: "https://other-user.example/")
    try fixture.addVisit(pk: 8, item: 6, order: 1, time: now)
    try fixture.addHistoryItem(pk: 7, id: sigmaOSTestUUID(307), user: 1, url: nil)
    try fixture.addHistoryItem(pk: 8, id: sigmaOSTestUUID(308), user: 1, url: "https://h1.example/")
    try fixture.addVisit(pk: 9, item: 8, order: 1, time: now.addingTimeInterval(-50))

    let capped = try read(fixture, maxHistoryItems: 3, maxVisitsPerItem: 2)
    XCTAssertEqual(capped.tags.map(\.name), ["Work", "Read later"])
    XCTAssertEqual(capped.tags.map(\.color), ["blue", "red"])
    XCTAssertEqual(capped.history.map(\.url), ["https://h3.example/", "https://h1.example/", "https://tagged.example/"])
    XCTAssertEqual(capped.stats.historyItemsInStore, 6)
    XCTAssertEqual(capped.stats.historyItems, 3)
    XCTAssertEqual(capped.stats.mergedDuplicateHistoryItems, 1)

    let h1 = capped.history[1]
    XCTAssertEqual(h1.id, sigmaOSTestUUID(301))
    XCTAssertEqual(h1.visitCount, 4)
    XCTAssertEqual(h1.visitCountScore, 400)
    XCTAssertEqual(h1.visits.map(\.time), [now.addingTimeInterval(-20), now.addingTimeInterval(-10)])
    XCTAssertEqual(h1.visits.map(\.title), ["v2", "v3"])
    XCTAssertEqual(h1.lastVisitTime, now.addingTimeInterval(-10))
    XCTAssertEqual(h1.overriddenTitle, "H1")
    XCTAssertEqual(h1.faviconURL, "https://h1.example/f.ico")
    XCTAssertEqual(capped.history[0].visitCountScore, 200, "recomputed, stored 999 ignored")
    XCTAssertEqual(capped.history[2].tagIDs, [sigmaOSTestUUID(501), sigmaOSTestUUID(502)])
    XCTAssertTrue(capped.warnings.contains { $0.contains("History capped") })

    let all = try read(fixture)
    XCTAssertEqual(all.history.map(\.url), [
      "https://h3.example/", "https://h1.example/", "https://h2.example/", "https://tagged.example/", "https://bookmark.example/",
    ])
    let bookmark = all.history[4]
    XCTAssertEqual(bookmark.visitCount, 0)
    XCTAssertEqual(bookmark.visitCountScore, 0)
    XCTAssertNil(bookmark.lastVisitTime)
    XCTAssertEqual(all.history[1].visits.count, 4)
    XCTAssertEqual(all.stats.visits, 8)
  }

  func testPagePreferencesTranslateSentinelsAndInvertedPopOuts() throws {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: userID, defaultPreference: 1)
    try fixture.insert("ZPAGEPREFERENCE", [
      "Z_PK": 1, "ZUSERDATAFORDEFAULT": 1, "ZENABLECAMERA": 2, "ZENABLEMICROPHONE": -1, "ZENABLEADBLOCKER": 1,
      "ZENABLEPOPOUTS": 0, "ZZOOMLEVEL": 1.0, "ZOPENIN": "quickSearch", "ZENABLEAUTOPLAY": 1,
    ])
    try fixture.insert("ZPAGEPREFERENCE", [
      "Z_PK": 2, "ZUSERDATA": 1, "ZHOST": "example.com", "ZENABLECAMERA": 0,
    ])
    try fixture.insert("ZPAGEPREFERENCE", [
      "Z_PK": 3, "ZUSERDATA": 1, "ZHOST": "Example.com", "ZID": .uuid(sigmaOSTestUUID(3)), "ZENABLECAMERA": -1, "ZENABLELOCATION": 0,
      "ZENABLEAUTOPLAY": 3, "ZENABLEADBLOCKER": -1, "ZENABLEPOPOUTS": 1, "ZZOOMLEVEL": .double(Double(Float(1.1))),
      "ZUSERAGENT": "Safari", "ZOPENIN": .text(sigmaOSTestUUID(10).uuidString),
    ])
    try fixture.insert("ZPAGEPREFERENCE", ["Z_PK": 4, "ZUSERDATA": 1, "ZHOST": "inherit.example", "ZZOOMLEVEL": -1.0, "ZENABLEPOPOUTS": -1])
    try fixture.insert("ZPAGEPREFERENCE", ["Z_PK": 5, "ZHOST": "someone-else.example"])
    try fixture.insert("ZPAGEPREFERENCE", ["Z_PK": 6, "ZUSERDATA": 1])

    let preferences = try read(fixture).pagePreferences
    XCTAssertEqual(preferences.map(\.host), [nil, "Example.com", "inherit.example"])

    let base = preferences[0]
    XCTAssertTrue(base.isDefault)
    XCTAssertEqual(base.camera, SigmaOSPagePreference.Permission.ask)
    XCTAssertNil(base.microphone)
    XCTAssertEqual(base.autoplay, SigmaOSPagePreference.Permission.always)
    XCTAssertEqual(base.adBlocker, 1)
    XCTAssertEqual(base.popOutsEnabled, true)
    XCTAssertEqual(base.zoomFactor, 1.0)
    XCTAssertEqual(base.chromiumZoomLevel, 0)
    XCTAssertEqual(base.openIn, "sharedWithMe")

    let host = preferences[1]
    XCTAssertEqual(host.id, sigmaOSTestUUID(3), "the newest row for a host wins")
    XCTAssertNil(host.camera)
    XCTAssertEqual(host.location, SigmaOSPagePreference.Permission.deny)
    XCTAssertEqual(host.autoplay, SigmaOSPagePreference.Permission.denyWithSound)
    XCTAssertNil(host.adBlocker)
    XCTAssertEqual(host.popOutsEnabled, false)
    XCTAssertEqual(host.zoomFactor, 1.1)
    XCTAssertEqual(host.userAgent, "Safari")
    XCTAssertEqual(host.openIn, sigmaOSTestUUID(10).uuidString)

    XCTAssertNil(preferences[2].zoomFactor)
    XCTAssertNil(preferences[2].popOutsEnabled)
    XCTAssertEqual(SigmaOSPagePreference(zoomFactor: 1.2).chromiumZoomLevel!, 1, accuracy: 1e-9)
  }

  // MARK: Metadata and robustness

  func testSourceStoreUUIDFromMetadataPlistThenColumn() throws {
    let fixture = try SigmaOSStoreFixture(storeUUID: "DDDDDDDD-0000-0000-0000-000000000001")
    try fixture.addUser(pk: 1, userID: userID)
    XCTAssertEqual(try read(fixture).sourceStoreUUID, "DDDDDDDD-0000-0000-0000-000000000001")

    try fixture.execute("UPDATE Z_METADATA SET Z_PLIST = NULL, Z_UUID = 'EEEEEEEE-0000-0000-0000-000000000002'")
    XCTAssertEqual(try read(fixture).sourceStoreUUID, "EEEEEEEE-0000-0000-0000-000000000002")
  }

  func testOlderSchemaWithMissingOptionalColumnsAndTables() throws {
    let fixture = try SigmaOSStoreFixture(
      omitTables: ["ZTAG", "Z_3TAGS", "ZPAGEPREFERENCE", "ZHISTORYVISIT"],
      omitColumns: [
        "ZTAB": ["ZREPORTDATA", "ZCOLLAPSECHILDREN", "ZLOCKEDURL"],
        "ZWORKSPACE": ["ZAUTOCLOSING", "ZARCHIVEDTIMESTAMP"],
      ]
    )
    try fixture.addUser(pk: 1, userID: userID, currentWorkspace: 10)
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "W", user: 1, order: 1, extra: ["ZAUTOCLOSING": 1])
    try fixture.addWorkspace(pk: 11, id: sigmaOSTestUUID(11), title: "Archived", archivedUser: 1, archivedAt: now)
    try fixture.addTab(pk: 1, id: sigmaOSTestUUID(1), workspace: 10, order: 1, url: "https://a.example/", extra: ["ZCOLLAPSECHILDREN": 1])
    try fixture.addTab(pk: 2, id: sigmaOSTestUUID(2), workspace: 10, order: 2, url: "sigma://newpage")
    try fixture.addHistoryItem(pk: 1, id: sigmaOSTestUUID(301), user: 1, url: "https://a.example/", score: 300)

    let snapshot = try read(fixture)
    XCTAssertEqual(snapshot.workspaces.map(\.title), ["W", "Archived"])
    XCTAssertFalse(snapshot.workspaces[0].autoClosing)
    XCTAssertNil(snapshot.workspaces[1].archivedTimestamp)
    XCTAssertEqual(snapshot.workspaces[0].tabs.map(\.url), ["https://a.example/"])
    XCTAssertFalse(snapshot.workspaces[0].tabs[0].collapseChildren)
    XCTAssertEqual(snapshot.history.map(\.visitCountScore), [300], "stored score kept when visits are unavailable")
    XCTAssertTrue(snapshot.tags.isEmpty)
    XCTAssertTrue(snapshot.pagePreferences.isEmpty)
    for expected in ["ZTAB.ZREPORTDATA", "ZWORKSPACE.ZAUTOCLOSING", "ZTAG", "ZPAGEPREFERENCE", "ZHISTORYVISIT"] {
      XCTAssertTrue(snapshot.warnings.contains { $0.contains(expected) }, "missing warning for \(expected)")
    }
  }

  func testStoreWithoutMetadataTablesStillReadsTagsByJoinTableName() throws {
    let fixture = try SigmaOSStoreFixture(omitTables: ["Z_PRIMARYKEY", "Z_METADATA"])
    try fixture.addUser(pk: 1, userID: userID)
    try fixture.insert("ZTAG", ["Z_PK": 1, "ZID": .uuid(sigmaOSTestUUID(501)), "ZNAME": "Tag", "ZUSERDATA": 1, "Z_FOK_USERDATA": 1])
    try fixture.addHistoryItem(pk: 1, id: nil, user: 1, url: "https://a.example/")
    try fixture.insert("Z_3TAGS", ["Z_3HISTORYITEMS": 1, "Z_9TAGS": 1, "Z_FOK_9TAGS": 1])

    let snapshot = try read(fixture)
    XCTAssertNil(snapshot.sourceStoreUUID)
    XCTAssertEqual(snapshot.history.first?.tagIDs, [sigmaOSTestUUID(501)])
    XCTAssertNil(snapshot.history.first?.id)
    XCTAssertTrue(snapshot.warnings.contains { $0.contains("Z_METADATA") })
  }

  func testStoreWithoutUserDataImportsEveryWorkspace() throws {
    let fixture = try SigmaOSStoreFixture(omitTables: ["ZUSERDATA"])
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "B", user: 1, order: 2)
    try fixture.addWorkspace(pk: 11, id: sigmaOSTestUUID(11), title: "A", user: 1, order: 1)
    let snapshot = try read(fixture)
    XCTAssertEqual(snapshot.workspaces.map(\.title), ["A", "B"])
    XCTAssertNil(snapshot.userID)
    XCTAssertTrue(snapshot.warnings.contains { $0.contains("ZUSERDATA") })
  }

  func testUnreadableFilesThrow() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SigmaOSReaderErrors-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let missing = directory.appendingPathComponent("missing.sqlite")
    XCTAssertThrowsError(try SigmaOSStoreReader(storeURL: missing).read()) { error in
      XCTAssertEqual(error as? SigmaOSStoreReaderError, .storeNotFound)
    }

    let garbage = directory.appendingPathComponent("garbage.sqlite")
    try Data(repeating: 0x42, count: 4096).write(to: garbage)
    XCTAssertThrowsError(try SigmaOSStoreReader(storeURL: garbage).read()) { error in
      guard case .cannotOpen? = error as? SigmaOSStoreReaderError else { return XCTFail("unexpected \(error)") }
    }

    let unrelated = try SigmaOSStoreFixture(omitTables: ["ZUSERDATA", "ZWORKSPACE", "ZTAB", "ZHISTORYITEM"])
    XCTAssertThrowsError(try SigmaOSStoreReader(storeURL: unrelated.storeURL).read()) { error in
      XCTAssertEqual(error as? SigmaOSStoreReaderError, .notASigmaOSStore)
    }
  }

  func testSnapshotJSONRoundTrip() throws {
    let fixture = try SigmaOSStoreFixture()
    try fixture.addUser(pk: 1, userID: userID, currentWorkspace: 10)
    try fixture.addWorkspace(pk: 10, id: sigmaOSTestUUID(10), title: "W", user: 1, order: 1)
    try fixture.addTab(pk: 1, id: sigmaOSTestUUID(1), workspace: 10, order: 1, url: "https://a.example/", extra: ["ZSNOOZEDATE": .date(now.addingTimeInterval(60))])
    try fixture.addHistoryItem(pk: 1, id: sigmaOSTestUUID(301), user: 1, url: "https://a.example/")
    try fixture.addVisit(pk: 1, item: 1, order: 1, time: now, title: "A")
    try fixture.insert("ZPAGEPREFERENCE", ["Z_PK": 1, "ZUSERDATAFORDEFAULT": 1, "ZZOOMLEVEL": 1.0])

    let snapshot = try read(fixture)
    let data = try JSONEncoder().encode(snapshot)
    XCTAssertEqual(try JSONDecoder().decode(SigmaOSSnapshot.self, from: data), snapshot)
  }
}
