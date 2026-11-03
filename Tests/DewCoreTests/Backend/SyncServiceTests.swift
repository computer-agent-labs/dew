import XCTest
@testable import DewCore

/// Sync's switches and account (`SyncService`): auto-sync belongs to an account, the switches are this Mac's, earlier
/// builds' keys move, and live sync follows them.
@MainActor
final class SyncServiceTests: XCTestCase {
  private var server: FakeLiveServer!
  private var backend: DewBackend!
  private var sync: SyncService!
  private var defaults: UserDefaults!
  private var toasts: [(title: String, negative: Bool)] = []

  override func setUp() async throws {
    server = FakeLiveServer()
    let config = DewBackendConfig.custom(api: URL(string: "https://api.test")!, deviceID: "mac-a", deviceName: "Mac A")
    backend = DewBackend(config: config, transport: server, tokenStore: MemoryDewTokenStore(), defaults: SyncFixtures.defaults())
    backend.toast = { [weak self] title, _, _, negative in self?.toasts.append((title, negative)) }
    await backend.account.signIn(email: "tester@example.com")
    await backend.account.submitCode("123456")
    XCTAssertTrue(backend.account.isSignedIn)
    defaults = SyncFixtures.defaults()
    SyncService.store(.session, in: defaults)
    defaults.set(FakeLiveServer.accountID.uuidString, forKey: SyncService.Keys.autoSyncAccount)
    defaults.set(FakeLiveServer.accountID.uuidString, forKey: SyncService.Keys.lastAccount)
    sync = SyncService(backend: backend, defaults: defaults, modals: ModalCenter())
  }

  func testAnotherAccountFindsAutoSyncOff() {
    sync.accountSeen(DewUser(id: UUID().uuidString, email: "someone@example.com"))
    XCTAssertTrue(sync.autoSync.isEmpty, "auto-sync is off for the new account")
    XCTAssertEqual(toasts.last?.title, "Auto-sync is off for someone@example.com")
    XCTAssertEqual(SyncService.storedAutoSync(in: defaults), [])
    XCTAssertNil(sync.lastSync, "the status is the new account's")
  }

  func testAutoSyncTurnedOnWhileSignedOutBelongsToTheNextAccount() {
    backend.account.logOut()
    sync.setAutoSync([.session], showNotification: false)
    XCTAssertNil(defaults.string(forKey: SyncService.Keys.autoSyncAccount))
    let other = UUID()
    sync.accountSeen(DewUser(id: other.uuidString, email: "c@example.com"))
    XCTAssertEqual(sync.autoSync, [.session], "kept")
    XCTAssertEqual(defaults.string(forKey: SyncService.Keys.autoSyncAccount), other.uuidString)
  }

  // MARK: Switches

  func testAutoSyncPreferenceToastAndLiveSyncFollowing() {
    let live = LiveSyncService(backend: backend, sources: LiveSyncSources(library: BrowserLibrary()), session: nil, history: nil)
    live.sync = sync
    sync.live = live
    sync.setAutoSync([.session, .cookies], showNotification: true)
    XCTAssertEqual(toasts.last?.title, "Auto-sync preferences updated!")
    XCTAssertEqual(defaults.string(forKey: SyncService.Keys.autoSyncAccount), FakeLiveServer.accountID.uuidString)
    XCTAssertTrue(live.isActive, "on with Workspaces & Pages")
    sync.setAutoSync([], showNotification: false)
    XCTAssertFalse(live.isActive)
    XCTAssertEqual(defaults.object(forKey: SyncService.Keys.syncsWorkspaces) as? Bool, false)
    XCTAssertEqual(defaults.object(forKey: SyncService.Keys.syncsCookies) as? Bool, false)
  }

  func testSyncNowWithAutoSyncOffSaysWhereToTurnItOn() async {
    sync.setAutoSync([], showNotification: false)
    await sync.syncNow()
    XCTAssertEqual(toasts.last?.title, "Sync is off")
  }

  /// Earlier builds saved auto-sync as a bitmask (with a Private Browsing bit); the explainer's flag
  /// (under both its earlier names) and what snapshot sync kept go.
  func testEarlierBuildsKeysMoveOrGo() {
    let defaults = SyncFixtures.defaults()
    defaults.set(7, forKey: "autoSync")
    defaults.set(true, forKey: "promptSyncAgreed")
    defaults.set(true, forKey: "syncExplainerAccepted")
    defaults.set(1.0, forKey: "sync.lastUploadTime")
    defaults.set("x", forKey: "sync.lastUploadHash.\(UUID().uuidString)")
    defaults.set(["a": "b"], forKey: "sync.outcomes.\(UUID().uuidString)")
    defaults.set(["f"], forKey: "sync.knownFingerprints.\(UUID().uuidString)")
    defaults.set(Data(), forKey: "sync.carryOver.\(UUID().uuidString)")
    SyncService.moveLegacyKeys(in: defaults)
    XCTAssertEqual(SyncService.storedAutoSync(in: defaults), [.session, .cookies])
    XCTAssertNil(defaults.object(forKey: "autoSync"))
    XCTAssertNil(defaults.object(forKey: "promptSyncAgreed"))
    XCTAssertNil(defaults.object(forKey: "syncExplainerAccepted"))
    XCTAssertFalse(defaults.dictionaryRepresentation().keys.contains { key in
      ["sync.lastUploadTime", "sync.lastUploadHash", "sync.outcomes", "sync.knownFingerprints", "sync.carryOver"].contains(where: key.hasPrefix)
    })
  }

  func testAutoSyncOptionsFollow1xRules() {
    XCTAssertEqual(AutoSyncOptions().toggling(.cookies), [.session, .cookies], "anything on turns the session on")
    XCTAssertEqual(AutoSyncOptions([.session, .cookies]).toggling(.session), [], "session off turns everything off")
    XCTAssertEqual(AutoSyncOptions([.session, .cookies]).toggling(.cookies), [.session])
    XCTAssertEqual(AutoSyncOptions([.session]).asStringsArray, ["Session"])
    XCTAssertEqual(AutoSyncOptions.tiles, [.session, .cookies])
  }

  func testLastSyncText() {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    XCTAssertEqual(SyncService.lastSyncText(status: .syncing, autoSync: [], hovering: false, lastSync: nil, now: now, ellipsis: ".."), "Syncing..")
    XCTAssertEqual(SyncService.lastSyncText(status: .idle, autoSync: [], hovering: true, lastSync: now, now: now), "Auto-sync off")
    XCTAssertEqual(SyncService.lastSyncText(status: .idle, autoSync: .session, hovering: true, lastSync: now, now: now), "Click to sync now")
    XCTAssertEqual(SyncService.lastSyncText(status: .idle, autoSync: .session, hovering: false, lastSync: now, now: now), "Last sync: a few seconds ago")
    XCTAssertEqual(SyncService.lastSyncText(status: .idle, autoSync: .session, hovering: false, lastSync: nil, now: now), "Not synced yet")
  }

  func testAccountUUIDs() {
    let uuid = "8A1F7C1E-6A8B-4F2B-9C1D-0E8F2B3A4C5D"
    XCTAssertEqual(SyncService.accountUUID(uuid).uuidString, uuid, "a UUID id is itself")
    let a = SyncService.accountUUID("jd7f3k2m9x")
    XCTAssertEqual(a, SyncService.accountUUID("jd7f3k2m9x"), "stable")
    XCTAssertNotEqual(a, SyncService.accountUUID("jd7f3k2m9y"))
    XCTAssertEqual(a.uuidString.dropFirst(14).first, "5", "a name-based (version 5) UUID")
  }
}
