import XCTest
@testable import DewCore

private let darkReader = "eimadpbcbfnmbkopoojfekhnkhdbieeh"
private let grammarly = "kbfnbcaeplbcioakkpcpgfkobkghlhen"
private let bitwarden = "nngceckbapebfimnlniiiahkandclblb"
private let ubol = "ddkjiahejlhfcafbddmgiahcphecmpfh"

/// The account's extensions and defaults as records, and the model's account set (`LiveExtensions.swift`,
/// `ExtensionsModel` › The account's extensions).
@MainActor
final class LiveExtensionsRecordsTests: XCTestCase {
  private let work = UUID().uuidString
  private let home = UUID().uuidString

  private func model(_ installed: [ExtensionInfo], settings: ExtensionSettings? = nil) -> (ExtensionsModel, MockExtensionsController) {
    let controller = MockExtensionsController(sample: false)
    controller.installed = installed
    return (ExtensionsModel(controller: controller, persistence: InMemoryExtensionSettingsPersistence(settings)), controller)
  }

  func testARecordHoldsWhereItIsOnAndAWorkspaceKeptHereIsLeftOut() {
    let synced = SyncedExtension(name: "Dark Reader", on: .workspaces, workspaces: [work: true, home: false])
    let record = LiveSyncRecords.webextRecord(synced) { $0 == self.home }
    XCTAssertEqual(record, ["name": .string("Dark Reader"), "on": .string("workspaces"), "pinned": .bool(false),
                            LiveSyncRecords.workspaceField(work)!: .string("pinned")])
    XCTAssertEqual(LiveSyncRecords.workspaceID(field: LiveSyncRecords.workspaceField(work)!), work)
    XCTAssertTrue(record.keys.allSatisfy { $0.range(of: "^[a-zA-Z][a-zA-Z0-9]{0,39}$", options: .regularExpression) != nil })
  }

  /// A record carries at most 37 workspace fields (the server takes 40 a change), the same ones each time.
  func testARecordCarriesAtMost37WorkspacesTheSameOnesEachTime() {
    let many = Dictionary(uniqueKeysWithValues: (0..<45).map { _ in (UUID().uuidString, false) })
    let record = LiveSyncRecords.webextRecord(SyncedExtension(name: "x", on: .workspaces, workspaces: many))
    XCTAssertEqual(record.count, 40)
    XCTAssertEqual(LiveSyncRecords.webextRecord(SyncedExtension(name: "x", on: .workspaces, workspaces: many)), record)
  }

  /// A value this build doesn't know (a newer build's, after a downgrade) doesn't empty `extensions.json`.
  func testAnUnknownValueDoesntEmptyTheFile() throws {
    let json = #"{"defaultPasswordManager":"nngceckbapebfimnlniiiahkandclblb","account":{"eimadpbcbfnmbkopoojfekhnkhdbieeh":{"name":"Dark Reader","on":"somewhere"}}}"#
    let settings = try JSONDecoder().decode(ExtensionSettings.self, from: Data(json.utf8))
    XCTAssertEqual(settings.account[darkReader]?.on, .everywhere)
    XCTAssertEqual(settings.defaultPasswordManager, bitwarden)
  }

  /// A change's fields go over this Mac's copy: another workspace's place stays, a kept workspace's isn't taken, and
  /// moving to everywhere leaves no workspace.
  func testFieldsMergeOverThisMacsCopy() {
    let mine = SyncedExtension(name: "Dark Reader", on: .workspaces, workspaces: [work: false])
    let other = UUID().uuidString, kept = UUID().uuidString
    let merged = LiveSyncRecords.syncedExtension([LiveSyncRecords.workspaceField(other)!: .string("pinned"),
                                                  LiveSyncRecords.workspaceField(kept)!: .string("on")],
                                                 over: mine, id: darkReader) { $0 == kept }
    XCTAssertEqual(merged?.workspaces, [work: false, other: true])
    XCTAssertEqual(LiveSyncRecords.syncedExtension(["on": .string("everywhere"), "pinned": .bool(true)], over: merged, id: darkReader)?.placement,
                   SyncedExtension(name: "", on: .everywhere, pinned: true))
    XCTAssertNil(LiveSyncRecords.syncedExtension(["pinned": .bool(true)], over: nil, id: darkReader), "no copy and no on: nothing to make")
    XCTAssertEqual(LiveSyncRecords.syncedExtension(["on": .string("somewhere")], over: mine, id: darkReader), mine, "a newer build's value: this Mac's stays")
  }

  /// A workspace this Mac showed and left goes null; one kept here is neither sent nor nulled.
  func testAWorkspaceLeftHereGoesNullAndAKeptOneIsLeftAlone() {
    let kept = UUID().uuidString
    let shown: LiveFields = ["on": .string("workspaces"), LiveSyncRecords.workspaceField(work)!: .string("on"),
                             LiveSyncRecords.workspaceField(kept)!: .string("pinned")]
    let mine: LiveFields = ["on": .string("everywhere"), "pinned": .bool(false), "name": .string("x")]
    let out = LiveSyncRecords.outgoingWebext(mine, shown: shown) { $0 == kept }
    XCTAssertEqual(out[LiveSyncRecords.workspaceField(work)!], .null)
    XCTAssertNil(out[LiveSyncRecords.workspaceField(kept)!])
  }

  /// What goes: a Web Store install, not an unpacked one (its id is shaped like a store id) nor a known ad blocker.
  func testOnlyWebStoreExtensionsThatArentAdBlockersGoWithTheAccount() {
    let (m, controller) = model([LiveMac.storeExtension(darkReader, "Dark Reader"), LiveMac.storeExtension(ubol, "uBlock Origin Lite"),
                                 LiveMac.storeExtension(grammarly, "Folder copy", unpacked: true)])
    XCTAssertEqual(Set(m.syncedExtensions.keys), [darkReader])
    XCTAssertEqual(m.syncedExtensions[darkReader]?.on, .everywhere)
    // The person installs another, and uninstalls one in dew://extensions: the account follows.
    controller.installed.append(LiveMac.storeExtension(bitwarden, "Bitwarden"))
    m.reloadInstalled()
    controller.installed.removeAll { $0.id == darkReader }
    m.reloadInstalled()
    XCTAssertEqual(Set(m.syncedExtensions.keys), [bitwarden])
  }

  /// The engine's profile lost (every extension gone at once): not the person's uninstalls, they stay the account's.
  func testEveryExtensionGoingAtOnceKeepsThemTheAccounts() {
    let (m, controller) = model([LiveMac.storeExtension(darkReader, "Dark Reader"), LiveMac.storeExtension(bitwarden, "Bitwarden")])
    m.move(darkReader, to: .workspace(UUID(uuidString: work)!), from: nil)
    controller.installed = []
    m.reloadInstalled()
    XCTAssertEqual(Set(m.syncedExtensions.keys), [darkReader, bitwarden])
    XCTAssertEqual(m.syncedInstallsWanted, [bitwarden, darkReader].sorted())
    // Back from the store: where it was.
    controller.installed.append(LiveMac.storeExtension(darkReader, "Dark Reader"))
    m.reloadInstalled()
    XCTAssertEqual(m.scope(of: darkReader, in: UUID(uuidString: work)!), .workspace(UUID(uuidString: work)!))
  }

  /// Another Mac's extension lands where the account has it; the default stays on everywhere here (held).
  func testASyncedInstallLandsWhereTheAccountHasItAndTheDefaultStaysOnEverywhere() {
    var settings = ExtensionSettings()
    settings.defaultPasswordManager = bitwarden
    let (m, controller) = model([LiveMac.storeExtension(bitwarden, "Bitwarden")], settings: settings)
    m.reloadInstalled()
    XCTAssertTrue(m.takeSynced(darkReader, SyncedExtension(name: "Dark Reader", on: .workspaces, workspaces: [work: true])))
    XCTAssertEqual(m.syncedInstallsWanted, [darkReader])
    controller.installed.append(LiveMac.storeExtension(darkReader, "Dark Reader"))
    m.reloadInstalled()
    let ws = UUID(uuidString: work)!
    XCTAssertEqual(m.scope(of: darkReader, in: ws), .workspace(ws))
    XCTAssertTrue(m.isPinned(darkReader, in: ws))
    XCTAssertNil(m.newlyInstalledID, "quiet: no New extension! popover")
    XCTAssertFalse(m.takeSynced(bitwarden, SyncedExtension(name: "Bitwarden", on: .off)), "the default's off isn't taken")
    XCTAssertEqual(m.scope(of: bitwarden, in: ws), .global)
  }

  /// The account takes it back (another Mac installed it again) while Chrome is uninstalling it for another Mac's
  /// uninstall: no removal goes up (the account would lose it everywhere), and it's wanted again.
  func testTheAccountTakingItBackMidUninstallRecordsNoRemoval() async {
    let controller = GatedUninstallController()
    controller.mock.installed = [LiveMac.storeExtension(darkReader, "Dark Reader")]
    let m = ExtensionsModel(controller: controller, persistence: InMemoryExtensionSettingsPersistence())
    final class Calls { var count = 0 }
    let wanted = Calls()
    m.onSyncedInstallsWanted = { wanted.count += 1 }
    m.takeSyncedRemoval(darkReader, union: false)
    for _ in 0..<1000 where !controller.isUninstalling { await Task.yield() }
    XCTAssertTrue(controller.isUninstalling, "Chrome is uninstalling it")
    m.takeSynced(darkReader, SyncedExtension(name: "Dark Reader"))
    controller.finishUninstall()
    await m.syncedUninstall?.value
    XCTAssertNil(m.info(darkReader), "Chrome uninstalled it")
    XCTAssertTrue(m.settings.removedHere.isEmpty, "no removal of this Mac's")
    XCTAssertNotNil(m.syncedExtensions[darkReader], "still the account's")
    XCTAssertEqual(m.syncedInstallsWanted, [darkReader])
    XCTAssertGreaterThan(wanted.count, 0, "the app installs it again")
  }

  /// A join keeps what's installed here over the account's uninstall; otherwise it goes.
  func testARemovalUninstallsUnlessThisMacIsJoining() async {
    let (m, controller) = model([LiveMac.storeExtension(darkReader, "Dark Reader")])
    m.takeSyncedRemoval(darkReader, union: true)
    XCTAssertNotNil(m.syncedExtensions[darkReader])
    XCTAssertNotNil(m.info(darkReader))
    m.takeSyncedRemoval(darkReader, union: false)
    XCTAssertNil(m.syncedExtensions[darkReader])
    await m.syncedUninstall?.value
    XCTAssertTrue(controller.installed.isEmpty)
    XCTAssertNil(m.syncedExtensions[darkReader], "not taken back in while it went")
  }

  /// The defaults as they go: the pick waiting for its install, and uBlock Origin Lite as Dew's own.
  func testTheDefaultsGoAsThePickWithUBlockOriginLiteAsDewsOwn() {
    var settings = ExtensionSettings()
    settings.defaultAdBlocker = ubol
    let (m, _) = model([LiveMac.storeExtension(ubol, "uBlock Origin Lite")], settings: settings)
    XCTAssertEqual(m.syncedDefault(.adBlocker), "dew")
    // Another Mac's password manager not installed here: waits, Dew Keychain still fills.
    m.takeSyncedDefault(bitwarden, kind: .passwordManager)
    XCTAssertEqual(m.settings.defaultPasswordManager, ExtensionDefaults.builtIn)
    XCTAssertEqual(m.pendingDefaults[.passwordManager], bitwarden)
    XCTAssertEqual(m.syncedDefault(.passwordManager), bitwarden, "the pick goes, not the old one")
    m.takeSynced(bitwarden, SyncedExtension(name: "Bitwarden"))
    XCTAssertTrue(m.syncedInstallsWanted.isEmpty, "the default's own install brings it")
    m.takeSyncedDefault("not an id!", kind: .passwordManager)
    XCTAssertEqual(m.pendingDefaults[.passwordManager], bitwarden)
  }
}

/// Two Macs on one server with extensions (`LiveExtensions.swift`).
@MainActor
final class LiveExtensionsSyncTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
  }

  /// Live sync notes an extensions change a moment later (it watches the model).
  private func noted() async { for _ in 0..<5 { await Task.yield() } }

  private func row(_ id: String) -> FakeLiveServer.Row? { server.row(LiveSyncRecords.webext, id) }

  func testAnExtensionInstalledOnOneMacInstallsOnTheOtherWhereItIsOn() async throws {
    let work = Fixture.workspace("Work", in: a.library)
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    a.extensions!.move(darkReader, to: .workspace(work.id), from: work.id)
    a.extensions!.setPinned(darkReader, in: work.id, pinned: true)
    b.useExtensions()
    try await a.start()
    try await b.start()
    XCTAssertEqual(b.extensions!.syncedInstallsWanted, [darkReader])
    b.installWanted()
    await noted()
    try await b.round()
    XCTAssertEqual(b.extensions!.scope(of: darkReader, in: work.id), .workspace(work.id))
    XCTAssertTrue(b.extensions!.isPinned(darkReader, in: work.id))
    // Installed later on A: B gets it too.
    a.install(grammarly, "Grammarly")
    await noted()
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.extensions!.syncedInstallsWanted, [grammarly])
  }

  func testAnUninstallOnOneMacUninstallsOnTheOthers() async throws {
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    try await a.round()
    try await a.extensions!.uninstall(darkReader)
    XCTAssertTrue(a.extensions!.settings.removedByAnotherMac.isEmpty, "A's own uninstall isn't another Mac's")
    await noted()
    try await a.round()
    XCTAssertNotNil(row(darkReader)?.deletedAt, "a tombstone")
    try await b.round()
    await b.finishSyncedUninstalls()
    XCTAssertTrue(b.extensionsController!.installed.isEmpty)
    XCTAssertEqual(b.extensions!.settings.removedByAnotherMac, [darkReader], "B knows another Mac took it off")
    await noted()
    try await b.round()
    XCTAssertNotNil(row(darkReader)?.deletedAt, "B's uninstall doesn't bring it back")
    // Installed on B again: no longer gone by another Mac's uninstall.
    b.extensionsController!.installed = [LiveMac.storeExtension(darkReader, "Dark Reader")]
    b.extensions!.reloadInstalled()
    XCTAssertTrue(b.extensions!.settings.removedByAnotherMac.isEmpty)
  }

  /// Each Mac's change of place stays: A puts it in one workspace, B (before hearing of it) in another.
  func testTwoMacsPuttingItInDifferentWorkspacesBothKeepTheirs() async throws {
    let one = Fixture.workspace("One", in: a.library), two = Fixture.workspace("Two", in: a.library)
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    try await a.round()
    a.extensions!.move(darkReader, to: .workspace(one.id), from: one.id)
    b.extensions!.move(darkReader, to: .workspace(two.id), from: two.id)
    await noted()
    try await a.round()
    try await b.round()
    try await a.round()
    for mac in [a!, b!] {
      XCTAssertTrue(mac.extensions!.isActive(darkReader, in: one.id), mac.deviceID)
      XCTAssertTrue(mac.extensions!.isActive(darkReader, in: two.id), mac.deviceID)
    }
  }

  /// `mac`'s next sync pulls a row a page; once all of `keys` are taken in and not applied yet, its Chrome list is
  /// refreshed and live sync looks at its extensions again (Chrome's list changing while a pull is still going). Returns
  /// whether that happened.
  private func refreshingMidPull(_ mac: LiveMac, once keys: [String]) async throws -> Bool {
    @MainActor final class Refreshed { var done = false }
    let refreshed = Refreshed()
    server.pullPageLimit = 1
    server.beforePull = {
      await Task { @MainActor in
        guard !refreshed.done, keys.allSatisfy(mac.live.state.unapplied.contains) else { return }
        refreshed.done = true
        mac.extensions!.reloadInstalled()
        for _ in 0..<5 { await Task.yield() }
      }.value
    }
    try await mac.round()
    server.beforePull = nil
    server.pullPageLimit = nil
    return refreshed.done
  }

  private func key(_ id: String) -> String { LiveRecordKey(LiveSyncRecords.webext, id).string }

  /// Another Mac's new place, taken in and not applied yet when this Mac's extensions are looked at again: it isn't
  /// taken for a workspace this Mac left, so it isn't sent back null.
  func testAnotherMacsPlaceTakenInButNotAppliedYetIsntSentBackAsLeft() async throws {
    let one = Fixture.workspace("One", in: a.library)
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    try await a.round()
    try await b.round()
    a.extensions!.move(darkReader, to: .workspace(one.id), from: one.id)
    await noted()
    try await a.round()
    // A row after it, so B's pull goes on to another page once it has A's.
    _ = Fixture.workspace("Later", in: a.library)
    try await a.round()
    let refreshed = try await refreshingMidPull(b, once: [key(darkReader)])
    XCTAssertTrue(refreshed, "B's extensions looked at again between taking A's row and applying it")
    XCTAssertTrue(b.extensions!.isActive(darkReader, in: one.id), "A's place applied on B")
    try await b.round()
    let field = try XCTUnwrap(LiveSyncRecords.workspaceField(one.id.uuidString))
    XCTAssertEqual(row(darkReader)?.fields[field] as? String, "on", "A's place stays the account's")
    try await a.round()
    XCTAssertTrue(a.extensions!.isActive(darkReader, in: one.id), "and A's")
  }

  /// An extension this Mac doesn't take (unpacked here under the same id) keeps the account's row as it is: another
  /// Mac's change taken in mid-pull isn't sent back as this Mac's (newer than it is), so that Mac's later move still
  /// wins; and a record new to this Mac (one it never showed) isn't emptied or deleted meanwhile.
  func testAnExtensionThisMacDoesntTakeDoesntSendBackAnotherMacsChangeTakenInMidPull() async throws {
    let one = Fixture.workspace("One", in: a.library)
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    a.extensions!.move(darkReader, to: .workspace(one.id), from: one.id)
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader", unpacked: true)])
    try await a.start()
    try await b.start()
    try await a.round()
    try await b.round()
    a.extensions!.move(darkReader, to: .disabled, from: one.id)
    a.install(grammarly, "Grammarly")
    await noted()
    try await a.round()
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "off")
    let grammarlyRow = try XCTUnwrap(row(grammarly), "Grammarly is the account's")
    _ = Fixture.workspace("Later", in: a.library)
    try await a.round()
    b.clock = a.clock + 100
    let refreshed = try await refreshingMidPull(b, once: [key(darkReader), key(grammarly)])
    XCTAssertTrue(refreshed, "B's extensions looked at again with both rows taken in and not applied")
    a.extensions!.move(darkReader, to: .global, from: nil)
    await noted()
    try await a.round()
    try await b.round()
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "everywhere", "A's later move stays the account's")
    XCTAssertNil(row(grammarly)?.deletedAt, "the record new to B isn't deleted")
    XCTAssertEqual(row(grammarly)?.fields as NSDictionary?, grammarlyRow.fields as NSDictionary, "nor changed")
    XCTAssertEqual(b.extensions!.syncedInstallsWanted, [grammarly], "B takes it in as the account's")
  }

  /// On only in A's private workspace, the account's "off" held over it: B's move to everywhere, taken in on A while A's
  /// pull is still going, isn't sent back as A's "workspaces" (off on every other Mac).
  func testAPrivateOnlyPlaceDoesntSendBackAnotherMacsEverywhereTakenInMidPull() async throws {
    let secret = Fixture.workspace("Secret", in: a.library)
    secret.isPrivate = true
    let shared = Fixture.workspace("Shared", in: a.library)
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    a.extensions!.move(darkReader, to: .workspace(secret.id), from: secret.id)
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    for mac in [b!, a!, b!, a!] {
      await noted()
      try await mac.round()
    }
    // B (which sees it nowhere) moves it to everywhere, then turns it off: A holds the account's "off".
    for to in [ExtensionScope.global, .disabled] {
      b.extensions!.move(darkReader, to: to, from: nil)
      await noted()
      try await b.round()
      try await a.round()
    }
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "off")
    XCTAssertTrue(a.extensions!.isActive(darkReader, in: secret.id))
    b.extensions!.move(darkReader, to: .global, from: nil)
    await noted()
    try await b.round()
    _ = Fixture.workspace("Later", in: b.library)
    try await b.round()
    a.clock = b.clock + 100
    let refreshed = try await refreshingMidPull(a, once: [key(darkReader)])
    XCTAssertTrue(refreshed, "A's extensions looked at again between taking B's row and applying it")
    try await a.round()
    try await b.round()
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "everywhere", "B's move stays the account's")
    XCTAssertTrue(b.extensions!.isActive(darkReader, in: shared.id), "and on everywhere on B")
  }

  /// On only in A's private workspace: B (which can't see it) keeps the account's "workspaces" instead of sending "off",
  /// and A's place stays through the round trips, and through B turning it off for real.
  func testAPrivateOnlyPlaceSurvivesRoundTripsAndAnOffElsewhere() async throws {
    let secret = Fixture.workspace("Secret", in: a.library)
    secret.isPrivate = true
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    a.extensions!.move(darkReader, to: .workspace(secret.id), from: secret.id)
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    for mac in [b!, a!, b!, a!] {
      await noted()
      try await mac.round()
    }
    XCTAssertTrue(a.extensions!.isActive(darkReader, in: secret.id), "A's private place stays")
    XCTAssertNotEqual(row(darkReader)?.fields["on"] as? String, "off", "B didn't send off")
    // B moves it to everywhere, then turns it off: A's private place is still A's.
    b.extensions!.move(darkReader, to: .global, from: nil)
    await noted()
    try await b.round()
    try await a.round()
    b.extensions!.move(darkReader, to: .disabled, from: nil)
    await noted()
    try await b.round()
    try await a.round()
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "off")
    XCTAssertTrue(a.extensions!.isActive(darkReader, in: secret.id), "off elsewhere leaves A's private place")
    await noted()
    try await a.round()
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "off", "A doesn't send its private place back as the account's")
  }

  /// A holds the account's "off" over its private place; then A's person puts it in a synced workspace: that goes up as
  /// the account's "workspaces", and B gets it there.
  func testAHeldOnDoesntSwallowALaterRealChange() async throws {
    let secret = Fixture.workspace("Secret", in: a.library)
    secret.isPrivate = true
    let shared = Fixture.workspace("Shared", in: a.library)
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    a.extensions!.move(darkReader, to: .workspace(secret.id), from: secret.id)
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    for mac in [b!, a!, b!, a!] {
      await noted()
      try await mac.round()
    }
    // B (which sees it nowhere: it's on only in A's private workspace) moves it to everywhere, then turns it off.
    b.extensions!.move(darkReader, to: .global, from: nil)
    await noted()
    try await b.round()
    try await a.round()
    b.extensions!.move(darkReader, to: .disabled, from: nil)
    await noted()
    try await b.round()
    try await a.round()
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "off")
    XCTAssertTrue(a.extensions!.isActive(darkReader, in: secret.id))
    a.extensions!.move(darkReader, to: .workspace(shared.id), from: shared.id)
    await noted()
    try await a.round()
    try await b.round()
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "workspaces")
    XCTAssertTrue(b.extensions!.isActive(darkReader, in: shared.id), "B has it in Shared")
  }

  /// On everywhere on both Macs; A's person moves it into A's private workspace only: B no longer has it on everywhere.
  func testMovingFromEverywhereToPrivateOnlyReachesTheOtherMac() async throws {
    let secret = Fixture.workspace("Secret", in: a.library)
    secret.isPrivate = true
    let shared = Fixture.workspace("Shared", in: a.library)
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    for mac in [a!, b!, a!] {
      await noted()
      try await mac.round()
    }
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "everywhere")
    XCTAssertTrue(b.extensions!.isActive(darkReader, in: shared.id))
    a.extensions!.move(darkReader, to: .workspace(secret.id), from: secret.id)
    await noted()
    try await a.round()
    try await b.round()
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "workspaces")
    XCTAssertFalse(b.extensions!.isActive(darkReader, in: shared.id), "off on B")
    XCTAssertTrue(a.extensions!.isActive(darkReader, in: secret.id), "A's private place stays")
  }

  /// B's uninstall for A failed and waits; then A installs it again: B's next launch keeps it (an uninstall would take its
  /// data, and the account would install it again).
  func testAPendingUninstallIsDroppedWhenTheAccountHasItAgain() async throws {
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    try await a.round()
    try await a.extensions!.uninstall(darkReader)
    await noted()
    try await a.round()
    b.extensionsController!.uninstallError = TestUninstallError()
    try await b.round()
    await b.finishSyncedUninstalls()
    XCTAssertEqual(b.extensions!.settings.pendingUninstalls, [darkReader])
    a.install(darkReader, "Dark Reader")
    await noted()
    try await a.round()
    try await b.round()
    XCTAssertTrue(b.extensions!.settings.pendingUninstalls.isEmpty, "dropped: the account has it again")
    b.extensionsController!.uninstallError = nil
    let relaunched = ExtensionsModel(controller: b.extensionsController!, persistence: b.extensionsFile)
    await relaunched.syncedUninstall?.value
    XCTAssertNotNil(relaunched.info(darkReader), "kept")
  }

  /// A's engine profile is wiped with Bitwarden as its password manager and uBlock Origin Lite as its blocker: the
  /// account's defaults stay, on every Mac; A's wait for their extensions again.
  func testAWipedEngineProfileKeepsTheAccountsDefaults() async throws {
    var settings = ExtensionSettings()
    settings.defaultPasswordManager = bitwarden
    settings.defaultAdBlocker = ubol
    a.extensionsFile.save(settings)
    b.extensionsFile.save(settings)
    let all = [LiveMac.storeExtension(darkReader, "Dark Reader"), LiveMac.storeExtension(bitwarden, "Bitwarden"),
               LiveMac.storeExtension(ubol, "uBlock Origin Lite")]
    a.useExtensions(all)
    b.useExtensions(all)
    try await a.start()
    try await b.start()
    try await a.round()
    try await b.round()
    a.extensionsController!.installed = []
    a.extensions!.reloadInstalled()
    XCTAssertEqual(a.extensions!.pendingDefaults[.passwordManager], bitwarden, "waits for Bitwarden again")
    XCTAssertEqual(a.extensions!.settings.defaultAdBlocker, ExtensionDefaults.builtIn, "Dew's own again: it installs again")
    await noted()
    try await a.round()
    try await b.round()
    let d = server.row(LiveSyncRecords.extDefaults, LiveSyncRecords.extDefaultsID)?.fields
    XCTAssertEqual(d?["passwordManager"] as? String, bitwarden)
    XCTAssertEqual(d?["adBlocker"] as? String, "dew")
    XCTAssertEqual(b.extensions!.settings.defaultPasswordManager, bitwarden)
    XCTAssertEqual(b.extensions!.settings.defaultAdBlocker, ubol, "B's blocker stays")
  }

  /// Another Mac's uninstall that doesn't go through here (Chrome refuses) never brings the extension back to the account;
  /// the next launch tries again.
  func testAFailedSyncedUninstallDoesntResurrectTheRecordAndIsTriedAgain() async throws {
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    try await a.round()
    try await a.extensions!.uninstall(darkReader)
    await noted()
    try await a.round()
    b.extensionsController!.uninstallError = TestUninstallError()
    try await b.round()
    await b.finishSyncedUninstalls()
    b.extensions!.reloadInstalled()
    await noted()
    try await b.round()
    try await a.round()
    XCTAssertNotNil(row(darkReader)?.deletedAt, "B didn't bring it back")
    XCTAssertTrue(a.extensions!.syncedInstallsWanted.isEmpty)
    XCTAssertEqual(b.extensions!.settings.pendingUninstalls, [darkReader], "kept for the next launch")
    // The next launch: Chrome takes it this time.
    b.extensionsController!.uninstallError = nil
    let relaunched = ExtensionsModel(controller: b.extensionsController!, persistence: b.extensionsFile)
    await relaunched.syncedUninstall?.value
    XCTAssertNil(relaunched.info(darkReader))
    XCTAssertTrue(relaunched.settings.pendingUninstalls.isEmpty)
  }

  /// A's extensions.json is lost (emptied) and it launches before Chrome's list is in: nothing of the account's is
  /// uninstalled anywhere, and A takes the account's set back.
  func testALostExtensionsFileUninstallsNothingAndTakesTheAccountsBack() async throws {
    let both = [LiveMac.storeExtension(darkReader, "Dark Reader"), LiveMac.storeExtension(grammarly, "Grammarly")]
    a.useExtensions(both)
    b.useExtensions(both)
    try await a.start()
    try await b.start()
    try await a.round()
    try await b.round()
    a.extensionsFile.save(ExtensionSettings())
    let controller = MockExtensionsController(sample: false)
    controller.installed = both
    controller.isInstalledListCurrent = false
    let fresh = ExtensionsModel(controller: controller, persistence: a.extensionsFile)
    a.extensionsOlderBuild = true
    try await a.relaunch()
    a.live.attachExtensions(fresh)
    await noted()
    try await a.round()
    XCTAssertNil(row(darkReader)?.deletedAt)
    XCTAssertNil(row(grammarly)?.deletedAt)
    try await b.round()
    await b.finishSyncedUninstalls()
    XCTAssertEqual(b.extensionsController!.installed.count, 2, "B keeps them")
    // Chrome's list comes in: the account's set is A's again.
    controller.isInstalledListCurrent = true
    fresh.reloadInstalled()
    await noted()
    try await a.round()
    XCTAssertEqual(Set(fresh.syncedExtensions.keys), [darkReader, grammarly])
    XCTAssertNil(row(darkReader)?.deletedAt)
  }

  /// A private workspace's place is this Mac's: it never reaches the record.
  func testAPrivateWorkspacesPlaceStaysOnItsMac() async throws {
    let secret = Fixture.workspace("Secret", in: a.library)
    secret.isPrivate = true
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    a.extensions!.move(darkReader, to: .workspace(secret.id), from: secret.id)
    try await a.start()
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "workspaces")
    XCTAssertNil(row(darkReader)?.fields[LiveSyncRecords.workspaceField(secret.id.uuidString)!])
  }

  /// A new Mac's extensions join the account's, over an uninstall on another Mac too.
  func testANewMacJoiningAddsItsExtensionsEvenOverAnUninstallElsewhere() async throws {
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await a.extensions!.uninstall(darkReader)
    await noted()
    try await a.round()
    XCTAssertNotNil(row(darkReader)?.deletedAt)
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader"), LiveMac.storeExtension(grammarly, "Grammarly")])
    try await b.start()
    try await b.round()
    XCTAssertNotNil(b.extensions!.info(darkReader), "kept on the joining Mac")
    XCTAssertNil(row(darkReader)?.deletedAt, "and the account's again")
    XCTAssertNotNil(row(grammarly))
    XCTAssertLessThan(row(grammarly)?.times["on"] ?? .infinity, (b.clock - 3600) * 1000,
                      "dated older than anything the account has (`firstTime(now:)`), as a join's: another Mac's wins")
    try await a.round()
    XCTAssertEqual(a.extensions!.syncedInstallsWanted, [darkReader, grammarly].sorted())
  }

  /// A new Mac whose syncs take the account's rows in and apply them but then keep failing (its pushes refused) still
  /// ends its first meeting with that apply: it doesn't keep its own over a later uninstall on another Mac, and once its
  /// pushes go through, the two agree.
  func testAFirstMeetingThatKeepsFailingStillEndsAndALaterUninstallWins() async throws {
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader"), LiveMac.storeExtension(grammarly, "Grammarly")])
    server.beforePushChanges = { device, _ in if device == "mac-b" { throw URLError(.networkConnectionLost) } }
    try await b.start()
    try await b.round()
    XCTAssertNotNil(b.live.lastError, "B's syncs fail")
    XCTAssertTrue(b.live.state.webextJoined, "met all the same")

    try await a.extensions!.uninstall(darkReader)
    await noted()
    try await a.round()
    XCTAssertNotNil(row(darkReader)?.deletedAt)
    try await b.round()

    // B's pushes go through: their answer brings A's uninstall.
    server.beforePushChanges = nil
    try await b.round()
    await b.finishSyncedUninstalls()
    await noted()
    try await b.round()
    try await a.round()
    XCTAssertNil(b.live.lastError)
    XCTAssertNil(b.extensions!.info(darkReader), "A's later uninstall wins on B")
    XCTAssertNotNil(row(darkReader)?.deletedAt, "not sent back")
    XCTAssertNil(row(grammarly)?.deletedAt, "B's own went up")
    XCTAssertEqual(a.extensions!.syncedInstallsWanted, [grammarly])
  }

  /// A Mac already syncing that updates to this build: the account's uninstall (taken in by its older build) wins, so it
  /// never brings back what was removed elsewhere.
  func testAMacThatUpdatesLosesToAnUninstallElsewhere() async throws {
    b.extensionsOlderBuild = true
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader"), LiveMac.storeExtension(grammarly, "Grammarly")])
    try await b.start()
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await a.extensions!.uninstall(darkReader)
    await noted()
    try await a.round()
    try await b.round()
    XCTAssertNotNil(b.extensions!.info(darkReader), "an older build leaves it")

    b.extensionsOlderBuild = false
    try await b.database.writer.write { try AppDatabase.applyLearnedRecords($0, keys: AppDatabase.extensionRecordKeys) }
    try await b.relaunch()
    try await b.round()
    await b.finishSyncedUninstalls()
    await noted()
    try await b.round()
    XCTAssertNil(b.extensions!.info(darkReader), "the account's uninstall wins")
    XCTAssertNotNil(row(darkReader)?.deletedAt)
    XCTAssertNotNil(row(grammarly), "what the account didn't have goes up")
    XCTAssertTrue(b.live.state.webextJoined)
  }

  /// A Mac away past the server's pruning downloads everything again: what it synced before and the server no longer
  /// has is uninstalled there.
  func testAMacBackAfterTombstonesWerePrunedUninstallsWhatTheServerNoLongerHas() async throws {
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    try await a.extensions!.uninstall(darkReader)
    await noted()
    try await a.round()
    server.pruneTombstones()
    XCTAssertNil(row(darkReader))
    try await b.round()
    await b.finishSyncedUninstalls()
    XCTAssertNil(b.extensions!.info(darkReader))
    await noted()
    try await b.round()
    XCTAssertNil(row(darkReader), "not sent back")
  }

  /// B's engine profile is wiped: the account keeps the extensions (no tombstones), and B installs them again.
  func testAWipedEngineProfileIsntTakenForUninstalls() async throws {
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader"), LiveMac.storeExtension(grammarly, "Grammarly")])
    try await a.start()
    a.extensionsController!.installed = []
    a.extensions!.reloadInstalled()
    await noted()
    try await a.round()
    XCTAssertNil(row(darkReader)?.deletedAt)
    XCTAssertNil(row(grammarly)?.deletedAt)
    XCTAssertEqual(a.extensions!.syncedInstallsWanted, [darkReader, grammarly].sorted())
  }

  /// Another Mac's password manager not installed here: the pick waits for its install (Dew Keychain fills meanwhile),
  /// isn't sent back as the old one, and takes over once it's in.
  func testADefaultWhoseExtensionIsntInstalledWaitsForIt() async throws {
    var settings = ExtensionSettings()
    settings.defaultPasswordManager = bitwarden
    a.extensionsFile.save(settings)
    a.useExtensions([LiveMac.storeExtension(bitwarden, "Bitwarden")])
    b.useExtensions()
    try await a.start()
    try await b.start()
    let model = b.extensions!
    XCTAssertEqual(model.settings.defaultPasswordManager, ExtensionDefaults.builtIn)
    XCTAssertEqual(model.pendingDefaults[.passwordManager], bitwarden)
    try await b.round()
    XCTAssertEqual(server.row(LiveSyncRecords.extDefaults, LiveSyncRecords.extDefaultsID)?.fields["passwordManager"] as? String, bitwarden)
    b.install(bitwarden, "Bitwarden")
    XCTAssertEqual(model.settings.defaultPasswordManager, bitwarden)
  }

  /// A new Mac's starting ad blocker ("dew") doesn't go over the account's "off", and Dew's own blocker waits for it
  /// (`awaitsAccountExtensions`, `onExtensionsJoined`).
  func testANewMacTakesTheAccountsAdBlockerAndWaitsForItFirst() async throws {
    var settings = ExtensionSettings()
    settings.defaultAdBlocker = ExtensionDefaults.off
    a.extensionsFile.save(settings)
    a.useExtensions()
    try await a.start()
    b.useExtensions()
    final class Joins { var count = 0; var waitedThen: Bool? }
    let joins = Joins()
    b.configureLive = { live in live.onExtensionsJoined = { [weak live] in joins.count += 1; joins.waitedThen = live?.awaitsAccountExtensions } }
    b.live.refresh()
    XCTAssertTrue(b.live.awaitsAccountExtensions, "on, and the account's choice not here yet")
    try await b.settle()
    await b.live.syncNow()
    try await b.settle()
    XCTAssertEqual(b.extensions!.settings.defaultAdBlocker, ExtensionDefaults.off)
    XCTAssertEqual(joins.count, 1)
    XCTAssertEqual(joins.waitedThen, false)
    try await b.round()
    XCTAssertEqual(joins.count, 1, "once")
    XCTAssertEqual(server.row(LiveSyncRecords.extDefaults, LiveSyncRecords.extDefaultsID)?.fields["adBlocker"] as? String, "off")
  }
}

private struct TestUninstallError: Error {}

/// An engine whose uninstall waits until the test lets it finish (`finishUninstall`).
@MainActor
private final class GatedUninstallController: ExtensionsController {
  let mock = MockExtensionsController(sample: false)
  private var gate: CheckedContinuation<Void, Never>?
  var isUninstalling: Bool { gate != nil }
  var installed: [ExtensionInfo] { mock.installed }
  var onChange: (@MainActor () -> Void)? {
    get { mock.onChange }
    set { mock.onChange = newValue }
  }
  var onInstallRequest: (@MainActor (any ExtensionInstallRequest) -> Void)? {
    get { mock.onInstallRequest }
    set { mock.onInstallRequest = newValue }
  }
  var webStoreURL: URL { mock.webStoreURL }
  func refresh() async {}
  func finishUninstall() {
    gate?.resume()
    gate = nil
  }
  func setEnabled(_ id: String, enabled: Bool) async throws { try await mock.setEnabled(id, enabled: enabled) }
  func acceptNewPermissions(_ id: String, version: String?) async throws { try await mock.acceptNewPermissions(id, version: version) }
  func uninstall(_ id: String) async throws {
    await withCheckedContinuation { gate = $0 }
    try await mock.uninstall(id)
  }
  func loadUnpacked(at url: URL) async throws -> String { try await mock.loadUnpacked(at: url) }
  func actionState(_ id: String, for tab: any BrowserHandle) -> ExtensionActionState? { mock.actionState(id, for: tab) }
  func openAction(_ id: String, for tab: any BrowserHandle, presentation: ExtensionPopupPresentation) async throws -> (any BrowserHandle)? {
    try await mock.openAction(id, for: tab, presentation: presentation)
  }
}

/// The store for the account's installs (`SyncedExtensionInstaller`): each id's answers in turn (the last one repeats),
/// an install landing in the engine's list; one held waits for `release`.
@MainActor
private final class ScriptedStore: WebStoreInstalling {
  enum Answer { case ok, unreachable, notOnStore, chrome(String) }
  let controller: MockExtensionsController
  let model: ExtensionsModel
  var answers: [String: [Answer]] = [:]
  private(set) var tries: [String: Int] = [:]
  var held: Set<String> = []
  private(set) var waiting: [String: CheckedContinuation<Void, Never>] = [:]

  init(controller: MockExtensionsController, model: ExtensionsModel) {
    self.controller = controller
    self.model = model
  }

  private func answer(_ id: String) -> Answer {
    let list = answers[id] ?? [.ok]
    return list[min(max((tries[id] ?? 1) - 1, 0), list.count - 1)]
  }

  func release(_ id: String) {
    held.remove(id)
    waiting.removeValue(forKey: id)?.resume()
  }

  func currentManifest(_ id: String) async -> WebStoreManifest.Lookup {
    tries[id, default: 0] += 1
    if held.contains(id) { await withCheckedContinuation { waiting[id] = $0 } }
    switch answer(id) {
    case .unreachable: return .unreachable
    case .notOnStore: return .notOnStore
    default: return .manifest("{}")
    }
  }

  func install(_ id: String, manifest: String, name: String) async -> (installed: Bool, result: String) {
    guard case .chrome(let words) = answer(id) else {
      controller.installed.append(LiveMac.storeExtension(id, name))
      model.reloadInstalled()
      return (true, "ok")
    }
    return (false, "error:\(words)")
  }

  func permissionWarnings(forManifest manifest: String) async -> [String]? { nil }
  func isInstalled(_ id: String) async -> Bool { controller.installed.contains { $0.id == id } }
}

/// The queue of the account's installs (`SyncedExtensionInstaller`).
@MainActor
final class SyncedExtensionInstallerTests: XCTestCase {
  private var controller: MockExtensionsController!
  private var model: ExtensionsModel!
  private var store: ScriptedStore!
  private var installer: SyncedExtensionInstaller!
  private var clock = Date(timeIntervalSince1970: 1_800_000_000)
  private var retries = 0
  private var landed: [[String]] = []
  private let json = "bcjindcccaagfpapjjmafapmmgkkhgoa"

  override func setUp() async throws {
    controller = MockExtensionsController(sample: false)
    model = ExtensionsModel(controller: controller, persistence: InMemoryExtensionSettingsPersistence())
    store = ScriptedStore(controller: controller, model: model)
    installer = SyncedExtensionInstaller(model: model) { [unowned self] in self.store }
    installer.now = { [unowned self] in self.clock }
    installer.scheduleRetry = { [unowned self] in self.retries += 1 }
    installer.didLand = { [unowned self] in self.landed.append($0) }
  }

  private func wanted(_ ids: [String]) {
    for id in ids { model.takeSynced(id, SyncedExtension(name: id)) }
  }

  func testWhatFailsForGoodIsntTriedAgainAndWhatFailsForNowWaitsForTheRetry() async {
    store.answers = [bitwarden: [.notOnStore], darkReader: [.chrome("Manifest file is invalid")],
                     grammarly: [.chrome("Download interrupted")], json: [.unreachable, .ok]]
    wanted([bitwarden, darkReader, grammarly, json])
    installer.start()
    await installer.run?.value
    XCTAssertEqual(model.settings.account[bitwarden]?.wontInstall, true, "not on the store")
    XCTAssertEqual(model.settings.account[darkReader]?.wontInstall, true, "Chrome refused its manifest")
    XCTAssertEqual(model.settings.account[grammarly]?.wontInstall, false, "a download interrupted is for now")
    XCTAssertEqual(retries, 1, "the hourly retry")
    // A row coming in meanwhile tries nothing again.
    installer.start()
    await installer.run?.value
    XCTAssertEqual(store.tries[json], 1)
    // The retry: what failed for now, once more.
    clock += SyncedExtensionInstaller.retryInterval
    installer.start(retrying: true)
    await installer.run?.value
    XCTAssertEqual(store.tries[json], 2)
    XCTAssertEqual(store.tries[grammarly], 2)
    XCTAssertEqual(store.tries[bitwarden], 1, "not again until its record changes")
    XCTAssertNotNil(model.info(json))
    XCTAssertEqual(landed, [[json]])
    XCTAssertTrue(SyncedExtensionInstaller.isLasting("error:Extension is blocklisted"))
    XCTAssertFalse(SyncedExtensionInstaller.isLasting("store unreachable"))
    XCTAssertFalse(SyncedExtensionInstaller.isLasting("error:install failed"))
  }

  /// The hourly retry landing while a run is under way runs once that one ends.
  func testARetryThatLandsMidRunRunsAfterIt() async {
    store.answers = [darkReader: [.unreachable, .ok]]
    store.held = [grammarly]
    wanted([darkReader, grammarly])
    installer.start()
    for _ in 0..<1000 where store.waiting[grammarly] == nil { await Task.yield() }
    XCTAssertEqual(store.tries[darkReader], 1, "failed for now before the held one")
    installer.start(retrying: true)
    store.release(grammarly)
    await installer.run?.value
    await installer.run?.value
    XCTAssertEqual(store.tries[darkReader], 2, "tried again after the run")
    XCTAssertNotNil(model.info(darkReader))
    XCTAssertNotNil(model.info(grammarly))
  }
}
