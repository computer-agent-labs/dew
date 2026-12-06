import XCTest
@testable import DewCore

@MainActor
final class SigmaOSCookieImportTests: XCTestCase {
  private var container: URL!
  private let user = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
  private let separate = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000001")!
  private let notSeparateAnymore = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!
  private let deletedInLibrary = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000003")!
  private let neverUsed = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000004")!
  private let privateOne = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000005")!
  private let archivedSeparate = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000006")!
  private let now = WebKitCookieFixtures.sigmaOSWrittenAt + 60

  override func setUpWithError() throws {
    container = FileManager.default.temporaryDirectory.appendingPathComponent("SigmaOSCookieImportTests-\(UUID().uuidString)/Data", isDirectory: true)
    try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: container.deletingLastPathComponent())
  }

  private func write(_ data: Data, user: UUID, workspace: UUID? = nil) throws {
    let url = workspace.map { SigmaOSStoreLocator.workspaceCookieFileURL(containerDataDirectory: container, userID: user, workspaceID: $0) }
      ?? SigmaOSStoreLocator.defaultCookieFileURL(containerDataDirectory: container, userID: user)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
  }

  private func store(_ names: [String], domain: String = ".work.test") -> Data {
    BinaryCookiesWriter().encode(names.map {
      CookieRecord(domain: domain, name: $0, path: "/", value: "v", isSecure: true, sameSite: .lax, expiresDate: now + 86_400, creationDate: now - 3600)
    }, now: now).data
  }

  private var sigmaOSWorkspaces: [SigmaOSWorkspace] {
    [
      SigmaOSWorkspace(id: separate, separateCookies: true),
      SigmaOSWorkspace(id: notSeparateAnymore, separateCookies: false),
      SigmaOSWorkspace(id: deletedInLibrary, separateCookies: true),
      SigmaOSWorkspace(id: neverUsed, separateCookies: true),
      SigmaOSWorkspace(id: privateOne, isPrivate: true, separateCookies: true),
      SigmaOSWorkspace(id: archivedSeparate, separateCookies: true, isArchived: true),
    ]
  }

  private var libraryProfiles: [UUID: ProfileKind] {
    [
      separate: .isolated(id: separate.uuidString),
      notSeparateAnymore: .shared,
      neverUsed: .isolated(id: neverUsed.uuidString),
      archivedSeparate: .isolated(id: archivedSeparate.uuidString),
    ]
  }

  private func populate() throws {
    try write(WebKitCookieFixtures.sigmaOSStore, user: user)
    try write(store(["a1", "a2"]), user: user, workspace: separate)
    try write(store(["b1"]), user: user, workspace: notSeparateAnymore)
    try write(store(["c1"]), user: user, workspace: deletedInLibrary)
    try write(store(["p1"]), user: user, workspace: privateOne)
    try write(store(["d1", "d2", "d3"]), user: user, workspace: archivedSeparate)
  }

  func testPlanMapsStoresToProfiles() throws {
    try populate()
    let plan = SigmaOSCookieImportPlan.make(containerDataDirectory: container, userID: user, sigmaOSWorkspaces: sigmaOSWorkspaces,
                                            libraryProfiles: libraryProfiles)
    XCTAssertEqual(plan.userID, user)
    XCTAssertEqual(plan.sources.map(\.profile), [.shared, .isolated(id: separate.uuidString), .isolated(id: archivedSeparate.uuidString)])
    XCTAssertEqual(plan.sources.map(\.store), [.userDefault, .workspace(separate), .workspace(archivedSeparate)])
    XCTAssertEqual(plan.skippedWorkspaceStores, 3, "not separate anymore, deleted in the library, private")
    XCTAssertEqual(plan.missingWorkspaceStores, 1, "separate but never loaded a page")
    XCTAssertFalse(plan.guessedAccount)
  }

  func testPlanWithoutTheOldStoreDiscoversTheAccount() throws {
    try populate()
    let other = UUID()
    try write(store(["x"]), user: other)
    let past = Date(timeIntervalSinceNow: -86_400)
    try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath:
      SigmaOSStoreLocator.defaultCookieFileURL(containerDataDirectory: container, userID: other).path)
    let plan = SigmaOSCookieImportPlan.make(containerDataDirectory: container, userID: nil, sigmaOSWorkspaces: nil, libraryProfiles: libraryProfiles)
    XCTAssertEqual(plan.userID, user, "the most recently written account")
    XCTAssertTrue(plan.guessedAccount)
    // Without SigmaOS's workspace list the library decides: the not-separate and the private store have no isolated
    // profile.
    XCTAssertEqual(plan.sources.map(\.store), [.userDefault, .workspace(separate), .workspace(archivedSeparate)])
    XCTAssertEqual(plan.skippedWorkspaceStores, 3)
    XCTAssertEqual(plan.missingWorkspaceStores, 0)
  }

  func testPlanSignedOutUsesWebKitsDefaultStore() throws {
    let file = container.appendingPathComponent("Library/Cookies/Cookies.binarycookies")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try store(["s"]).write(to: file)
    let plan = SigmaOSCookieImportPlan.make(containerDataDirectory: container, userID: nil, sigmaOSWorkspaces: [], libraryProfiles: [:])
    XCTAssertNil(plan.userID)
    XCTAssertEqual(plan.sources, [SigmaOSCookieSource(store: .userDefault, file: file, profile: .shared)])
  }

  func testPlanWithNothingOnDisk() {
    let plan = SigmaOSCookieImportPlan.make(containerDataDirectory: container, userID: user, sigmaOSWorkspaces: sigmaOSWorkspaces, libraryProfiles: libraryProfiles)
    XCTAssertTrue(plan.sources.isEmpty)
    XCTAssertEqual(plan.missingWorkspaceStores, 4)
  }

  func testImportIntoSharedAndIsolatedProfiles() async throws {
    try populate()
    let plan = SigmaOSCookieImportPlan.make(containerDataDirectory: container, userID: user, sigmaOSWorkspaces: sigmaOSWorkspaces,
                                            libraryProfiles: libraryProfiles)
    let engine = MockBrowserEngine(loadDuration: .zero)
    engine.rejectCookie = { $0.name == "hdr-dom-localhost" }  // e.g. Chromium refusing a domain it can't set
    let summary = await SigmaOSCookieImporter(engine: engine).run(plan, now: now)

    XCTAssertEqual(summary.stores.map(\.profile), ["shared", "workspace", "workspace"])
    let shared = summary.stores[0]
    XCTAssertEqual(shared.found, 26)
    XCTAssertEqual(shared.conversion.accepted, 25)
    XCTAssertEqual(shared.rejectedByEngine, 1)
    XCTAssertEqual(shared.imported, 24)
    XCTAssertEqual(summary.stores[1].imported, 2)
    XCTAssertEqual(summary.stores[2].imported, 3)
    XCTAssertEqual(summary.imported, 29)
    XCTAssertEqual(summary.found, 31)
    XCTAssertEqual(summary.skippedWorkspaceStores, 3)
    XCTAssertEqual(summary.missingWorkspaceStores, 1)

    let sharedCookies = await engine.allCookies(profile: .shared)
    XCTAssertEqual(sharedCookies.count, 24)
    XCTAssertFalse(sharedCookies.contains { $0.name == "a1" }, "workspace cookies stay in their profile")
    let isolated = await engine.allCookies(profile: .isolated(id: separate.uuidString))
    XCTAssertEqual(isolated.map(\.name), ["a1", "a2"])
    XCTAssertTrue(isolated.allSatisfy { $0.isSecure && $0.sameSite == .lax && $0.creationDate == self.now - 3600 })
    XCTAssertFalse(engine.cookieStores.keys.contains { $0.isIncognito }, "nothing goes off the record (SigmaOS private stores weren't persistent)")

    // Running again imports nothing new: the profiles' own cookies win.
    let again = await SigmaOSCookieImporter(engine: engine).run(plan, now: now)
    XCTAssertEqual(again.imported, 0)
    XCTAssertEqual(again.stores[0].conversion.skippedExisting, 24)
    XCTAssertEqual(again.stores[0].rejectedByEngine, 1, "only the cookie the engine refused is offered again")
    XCTAssertEqual(again.stores[1].conversion.skippedExisting, 2)
    XCTAssertTrue(again.description.hasPrefix("0 of 31 cookies imported into 3 profiles"), again.description)
  }

  func testUnreadableStoreIsCountedNotFatal() async throws {
    try write(Data("not cookies".utf8), user: user)
    try write(store(["a1"]), user: user, workspace: separate)
    let plan = SigmaOSCookieImportPlan.make(containerDataDirectory: container, userID: user, sigmaOSWorkspaces: sigmaOSWorkspaces,
                                            libraryProfiles: libraryProfiles)
    let engine = MockBrowserEngine(loadDuration: .zero)
    let summary = await SigmaOSCookieImporter(engine: engine).run(plan, now: now)
    XCTAssertEqual(summary.unreadableStores, 1)
    XCTAssertEqual(summary.imported, 1)
    XCTAssertEqual(summary.profiles, 1)
    XCTAssertTrue(summary.description.contains("1 unreadable store"), summary.description)
  }

  func testSummaryNeverContainsCookieData() async throws {
    try populate()
    let plan = SigmaOSCookieImportPlan.make(containerDataDirectory: container, userID: user, sigmaOSWorkspaces: sigmaOSWorkspaces,
                                            libraryProfiles: libraryProfiles)
    let summary = await SigmaOSCookieImporter(engine: MockBrowserEngine(loadDuration: .zero)).run(plan, now: now)
    let json = String(decoding: try JSONEncoder().encode(summary), as: UTF8.self) + summary.description
    for secret in ["probe.test", "api-", "hdr-", "work.test", "a1", user.uuidString, separate.uuidString] {
      XCTAssertFalse(json.contains(secret), secret)
    }
  }
}
