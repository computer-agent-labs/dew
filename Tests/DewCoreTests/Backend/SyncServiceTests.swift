import XCTest
@testable import DewCore

/// Sync's switches (`SyncService`): earlier builds' keys move, the auto-sync options' rules, the status text and the
/// account ids.
@MainActor
final class SyncServiceTests: XCTestCase {
  /// Earlier builds saved auto-sync as a bitmask (with its Private Browsing bit) and the explainer under an older name;
  /// what snapshot sync kept goes.
  func testEarlierBuildsKeysMoveOrGo() {
    let defaults = SyncFixtures.defaults()
    defaults.set(7, forKey: "autoSync")
    defaults.set(true, forKey: "promptSyncAgreed")
    defaults.set(1.0, forKey: "sync.lastUploadTime")
    defaults.set("x", forKey: "sync.lastUploadHash.\(UUID().uuidString)")
    defaults.set(["a": "b"], forKey: "sync.outcomes.\(UUID().uuidString)")
    defaults.set(["f"], forKey: "sync.knownFingerprints.\(UUID().uuidString)")
    defaults.set(Data(), forKey: "sync.carryOver.\(UUID().uuidString)")
    SyncService.moveLegacyKeys(in: defaults)
    XCTAssertEqual(SyncService.storedAutoSync(in: defaults), [.session, .cookies])
    XCTAssertTrue(defaults.bool(forKey: SyncService.Keys.explainerAccepted))
    XCTAssertNil(defaults.object(forKey: "autoSync"))
    XCTAssertNil(defaults.object(forKey: "promptSyncAgreed"))
    XCTAssertFalse(defaults.dictionaryRepresentation().keys.contains { key in
      ["sync.lastUploadTime", "sync.lastUploadHash", "sync.outcomes", "sync.knownFingerprints", "sync.carryOver"].contains(where: key.hasPrefix)
    })
  }

  func testAutoSyncOptionsToggleRules() {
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
