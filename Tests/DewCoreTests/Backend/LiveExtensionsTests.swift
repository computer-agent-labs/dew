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

  /// A record holds each profile's state, and for builds from before profiles `on` and `pinned` as they read them:
  /// everywhere (pinned in every profile), off, or "profiles" while it's on in some only.
  func testARecordHoldsEachProfilesStateAndAnOnOlderBuildsRead() {
    let work = UUID(), personal = BrowserProfile.personalID
    let mixed = SyncedExtension.summarized(name: "Dark Reader", profiles: [personal.uuidString: .off, work.uuidString: .pinned],
                                           profileIDs: [personal, work])
    XCTAssertEqual(LiveSyncRecords.webextRecord(mixed),
                   ["name": .string("Dark Reader"), "on": .string("profiles"), "pinned": .bool(false),
                    LiveSyncRecords.profileField(personal.uuidString)!: .string("off"), LiveSyncRecords.profileField(work.uuidString)!: .string("pinned")])
    XCTAssertEqual(LiveSyncRecords.profileID(field: LiveSyncRecords.profileField(work.uuidString)!), work.uuidString)
    let pinned = SyncedExtension.summarized(name: "x", profiles: [personal.uuidString: .pinned, work.uuidString: .pinned], profileIDs: [personal, work])
    XCTAssertEqual([pinned.on.rawValue, "\(pinned.pinned)"], ["everywhere", "true"])
    let on = SyncedExtension.summarized(name: "x", profiles: [personal.uuidString: .pinned], profileIDs: [personal, work])
    XCTAssertEqual([on.on.rawValue, "\(on.pinned)"], ["everywhere", "false"], "a profile with none of its own is on, not pinned")
    let off = SyncedExtension.summarized(name: "x", profiles: [personal.uuidString: .off, work.uuidString: .off], profileIDs: [personal, work])
    XCTAssertEqual(off.on, .off)
    XCTAssertTrue(LiveSyncRecords.webextRecord(mixed).keys.allSatisfy { $0.range(of: "^[a-zA-Z][a-zA-Z0-9]{0,39}$", options: .regularExpression) != nil })
  }

  /// A record carries at most 37 profile fields (the server takes 40 a change), the same ones each time.
  func testARecordCarriesAtMost37ProfilesTheSameOnesEachTime() {
    let many = Dictionary(uniqueKeysWithValues: (0..<45).map { _ in (UUID().uuidString, ExtensionProfileState.on) })
    let record = LiveSyncRecords.webextRecord(SyncedExtension(name: "x", profiles: many))
    XCTAssertEqual(record.count, 40)
    XCTAssertEqual(LiveSyncRecords.webextRecord(SyncedExtension(name: "x", profiles: many)), record)
  }

  /// A value this build doesn't know (a newer build's, after a downgrade) doesn't empty `extensions.json`.
  func testAnUnknownValueDoesntEmptyTheFile() throws {
    let json = #"{"defaultPasswordManager":"nngceckbapebfimnlniiiahkandclblb","account":{"eimadpbcbfnmbkopoojfekhnkhdbieeh":{"name":"Dark Reader","on":"somewhere","profiles":{"A":"sometimes","B":"pinned"}}}}"#
    let settings = try JSONDecoder().decode(ExtensionSettings.self, from: Data(json.utf8))
    XCTAssertEqual(settings.account[darkReader]?.on, .everywhere)
    XCTAssertEqual(settings.account[darkReader]?.profiles, ["B": .pinned])
    XCTAssertEqual(settings.defaultPasswordManager, bitwarden)
  }

  /// `extensions.json` as a build from before profiles saves it (it keeps the top-level keys it doesn't know, and only
  /// those): each account entry loses its `profiles`, and one it took in while it ran has none.
  private func savedByAnOlderBuild(_ url: URL, adding added: [String: JSONValue] = [:]) throws {
    var file = try XCTUnwrap(JSONValue.decode(Data(contentsOf: url))?.object)
    var account = file["account"]?.object ?? [:]
    for (id, entry) in account { account[id] = .object((entry.object ?? [:]).filter { $0.key != "profiles" }) }
    for (id, entry) in added { account[id] = entry }
    file["account"] = .object(account)
    try JSONEncoder().encode(JSONValue.object(file)).write(to: url)
  }

  private func fileURL() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    return dir.appendingPathComponent("extensions.json")
  }

  /// An older build ran on the data and saved `extensions.json`: an extension of the account not installed here keeps
  /// every profile's state, and its record goes up as it was (no profile's field null). One that build took in while it
  /// ran is kept, to install (its states come with its record again: `testAMacBackFromAnOlderBuildTakesTheAccountsNewerStates`).
  func testAnOlderBuildsSaveKeepsTheAccountsStatesAndSendsNoNulls() throws {
    let url = try fileURL()
    let work = UUID(), personal = BrowserProfile.personalID
    let host = InMemoryExtensionProfilesHost()
    host.extensionProfileIDs = [personal, work]
    let controller = MockExtensionsController(sample: false)
    let before = ExtensionsModel(controller: controller, persistence: JSONFileExtensionSettingsPersistence(url: url), host: host)
    let states: [String: ExtensionProfileState] = [personal.uuidString: .pinned, work.uuidString: .off]
    before.takeSynced(darkReader, SyncedExtension(name: "Dark Reader", profiles: states))
    let shown = LiveSyncRecords.webextRecord(try XCTUnwrap(before.syncedExtensions[darkReader]))

    try savedByAnOlderBuild(url, adding: [bitwarden: .object(["name": .string("Bitwarden"), "on": .string("everywhere"), "pinned": .bool(false)])])
    let after = ExtensionsModel(controller: controller, persistence: JSONFileExtensionSettingsPersistence(url: url), host: host)
    XCTAssertEqual(after.settings.account[darkReader]?.profiles, states)
    let out = LiveSyncRecords.outgoingWebext(LiveSyncRecords.webextRecord(try XCTUnwrap(after.syncedExtensions[darkReader])), shown: shown)
    XCTAssertFalse(out.values.contains(.null), "\(out)")
    XCTAssertEqual(out, shown)
    XCTAssertTrue(after.syncedInstallsWanted.contains(bitwarden), "kept, to install")
  }

  /// An older build's save of the whole library can drop its row of extension states (it writes back only the settings
  /// it knows): they come back from `extensions.json`, which keeps a copy that build leaves alone, rather than from the
  /// earlier builds' lists again.
  func testStatesTheLibraryLostComeBackFromTheFileNotTheOldLists() throws {
    let url = try fileURL()
    let personal = BrowserProfile.personalID
    var old = ExtensionSettings()
    old.globalActiveIDs = [ubol]
    old.knownIDs = [ubol]
    JSONFileExtensionSettingsPersistence(url: url).save(old)
    let controller = MockExtensionsController(sample: false)
    controller.installed = [LiveMac.storeExtension(ubol, "uBlock Origin Lite")]
    let host = InMemoryExtensionProfilesHost()
    let model = ExtensionsModel(controller: controller, persistence: JSONFileExtensionSettingsPersistence(url: url), host: host)
    XCTAssertTrue(model.isOn(ubol, inProfile: personal), "moved from the old lists")
    model.setOn(ubol, false, inProfiles: [personal])

    let lostRow = InMemoryExtensionProfilesHost()
    let again = ExtensionsModel(controller: controller, persistence: JSONFileExtensionSettingsPersistence(url: url), host: lostRow)
    XCTAssertFalse(again.isOn(ubol, inProfile: personal), "turned off since: not moved from the old lists again")
    XCTAssertEqual(lostRow.extensionStates, host.extensionStates)
  }

  /// A row's profile fields go over this Mac's copy: another profile's state stays, a null drops one, a deleted profile's
  /// is let go, and an `on` or `pinned` beside them (an older build's) changes nothing.
  func testProfileFieldsMergeOverThisMacsCopy() {
    let work = UUID().uuidString, other = UUID().uuidString, gone = UUID().uuidString
    let mine = SyncedExtension(name: "Dark Reader", profiles: [work: .on, other: .off])
    let taken = LiveSyncRecords.syncedExtension([LiveSyncRecords.profileField(other)!: .string("pinned"), LiveSyncRecords.profileField(gone)!: .string("on"),
                                                 "on": .string("everywhere"), "pinned": .bool(true)],
                                                over: mine, id: darkReader, deletedProfiles: [gone]) { _ in XCTFail("not an older build's"); return [:] }
    XCTAssertEqual(taken?.perProfile, true)
    XCTAssertEqual(taken?.synced.profiles, [work: .on, other: .pinned])
    let dropped = LiveSyncRecords.syncedExtension([LiveSyncRecords.profileField(work)!: .null], over: taken?.synced, id: darkReader) { _ in [:] }
    XCTAssertEqual(dropped?.synced.profiles, [other: .pinned])
    XCTAssertNil(LiveSyncRecords.syncedExtension(["pinned": .bool(true)], over: nil, id: darkReader) { _ in [:] }, "no copy and no on: nothing to make")
  }

  /// An older build's record (no profile fields) maps to profiles as this Mac's migration maps its own: everywhere on (and
  /// pinned) in every profile, workspaces on in theirs (pinned where pinned), off off everywhere; its "profiles" (only a
  /// profile-aware build writes it) changes nothing.
  func testAnOlderBuildsRecordMapsToProfiles() {
    let host = InMemoryExtensionProfilesHost()
    let work = UUID(), workSpace = UUID(), homeSpace = UUID(), elsewhere = UUID()
    host.extensionProfileIDs = [BrowserProfile.personalID, work]
    host.workspaceProfiles = [workSpace: work, homeSpace: BrowserProfile.personalID]
    let m = ExtensionsModel(controller: MockExtensionsController(sample: false), persistence: InMemoryExtensionSettingsPersistence(), host: host)
    let (p, w) = (BrowserProfile.personalID.uuidString, work.uuidString)
    func map(_ fields: LiveFields, over current: SyncedExtension? = nil) -> [String: ExtensionProfileState]? {
      let taken = LiveSyncRecords.syncedExtension(fields, over: current, id: darkReader, mapOlder: m.profileStates(of:))
      XCTAssertEqual(taken?.perProfile ?? false, false)
      return taken?.synced.profiles
    }
    XCTAssertEqual(map(["on": .string("everywhere"), "pinned": .bool(true)]), [p: .pinned, w: .pinned])
    XCTAssertEqual(map(["on": .string("everywhere"), "pinned": .bool(false)]), [p: .on, w: .on])
    XCTAssertEqual(map(["on": .string("off")]), [p: .off, w: .off])
    XCTAssertEqual(map(["on": .string("workspaces"), LiveSyncRecords.workspaceField(workSpace.uuidString)!: .string("pinned"),
                        LiveSyncRecords.workspaceField(elsewhere.uuidString)!: .string("on")]), [p: .off, w: .pinned],
                   "a workspace this Mac doesn't have turns nothing on")
    XCTAssertEqual(map(["on": .string("workspaces"), LiveSyncRecords.workspaceField(homeSpace.uuidString)!: .string("on")]), [p: .on, w: .off])
    let theirs = SyncedExtension(name: "Dark Reader", profiles: [p: .pinned, w: .on])
    XCTAssertEqual(map(["on": .string("profiles")], over: theirs), theirs.profiles)
    // A profile another Mac has that this one doesn't keeps its state.
    let far = UUID().uuidString
    XCTAssertEqual(map(["on": .string("off")], over: SyncedExtension(name: "x", profiles: [far: .pinned])), [p: .off, w: .off, far: .pinned])
  }

  /// A field this Mac showed and doesn't send any more goes null: an older build's workspace, or a deleted profile's.
  func testAWorkspaceOrProfileLeftHereGoesNull() {
    let work = UUID().uuidString, gone = UUID().uuidString
    let shown: LiveFields = ["on": .string("workspaces"), LiveSyncRecords.workspaceField(work)!: .string("on"),
                             LiveSyncRecords.profileField(gone)!: .string("pinned"), LiveSyncRecords.profileField(work)!: .string("on")]
    let mine: LiveFields = ["on": .string("everywhere"), "pinned": .bool(false), "name": .string("x"), LiveSyncRecords.profileField(work)!: .string("on")]
    let out = LiveSyncRecords.outgoingWebext(mine, shown: shown)
    XCTAssertEqual(out[LiveSyncRecords.workspaceField(work)!], .null)
    XCTAssertEqual(out[LiveSyncRecords.profileField(gone)!], .null)
    XCTAssertEqual(out[LiveSyncRecords.profileField(work)!], .string("on"))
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
    let host = InMemoryExtensionProfilesHost()
    let work = UUID()
    host.extensionProfileIDs = [BrowserProfile.personalID, work]
    let controller = MockExtensionsController(sample: false)
    controller.installed = [LiveMac.storeExtension(darkReader, "Dark Reader"), LiveMac.storeExtension(bitwarden, "Bitwarden")]
    let m = ExtensionsModel(controller: controller, persistence: InMemoryExtensionSettingsPersistence(), host: host)
    m.setOn(darkReader, false, inProfiles: [BrowserProfile.personalID])
    m.setPinned(darkReader, inProfile: work, pinned: true)
    controller.installed = []
    m.reloadInstalled()
    XCTAssertEqual(Set(m.syncedExtensions.keys), [darkReader, bitwarden])
    XCTAssertEqual(m.syncedInstallsWanted, [bitwarden, darkReader].sorted())
    // Back from the store: as it was in each profile.
    host.extensionStates = ExtensionProfileStates()
    controller.installed.append(LiveMac.storeExtension(darkReader, "Dark Reader"))
    m.reloadInstalled()
    XCTAssertEqual(m.state(darkReader, inProfile: BrowserProfile.personalID), .off)
    XCTAssertEqual(m.state(darkReader, inProfile: work), .pinned)
  }

  /// Another Mac's extension lands as the account has it in each profile; the default stays on in every profile here.
  func testASyncedInstallLandsAsTheAccountHasItAndTheDefaultStaysOnEverywhere() {
    let host = InMemoryExtensionProfilesHost()
    let work = UUID()
    host.extensionProfileIDs = [BrowserProfile.personalID, work]
    var settings = ExtensionSettings()
    settings.defaultPasswordManager = bitwarden
    let controller = MockExtensionsController(sample: false)
    controller.installed = [LiveMac.storeExtension(bitwarden, "Bitwarden")]
    let m = ExtensionsModel(controller: controller, persistence: InMemoryExtensionSettingsPersistence(settings), host: host)
    let (p, w) = (BrowserProfile.personalID.uuidString, work.uuidString)
    m.takeSynced(darkReader, SyncedExtension(name: "Dark Reader", profiles: [p: .off, w: .pinned]))
    XCTAssertEqual(m.syncedInstallsWanted, [darkReader])
    controller.installed.append(LiveMac.storeExtension(darkReader, "Dark Reader"))
    m.reloadInstalled()
    XCTAssertFalse(m.isOn(darkReader, inProfile: BrowserProfile.personalID))
    XCTAssertTrue(m.isPinned(darkReader, inProfile: work))
    XCTAssertNil(m.newlyInstalledID, "quiet: no New extension! popover")
    m.takeSynced(bitwarden, SyncedExtension(name: "Bitwarden", profiles: [p: .off, w: .off]))
    XCTAssertTrue(m.profileIDs.allSatisfy { m.isOn(bitwarden, inProfile: $0) }, "the default stays on in every profile")
    XCTAssertEqual(m.syncedExtensions[bitwarden]?.profiles, [p: .off, w: .off], "and the account's states aren't sent back over")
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

  /// A profile on both Macs (its record went with the library), Dark Reader's states in it and in Personal.
  private func workProfile() -> BrowserProfile {
    let work = BrowserProfile(name: "Work", color: .green)
    a.library.addProfile(work)
    return work
  }

  private func field(_ profile: UUID) -> String { LiveSyncRecords.profileField(profile.uuidString)! }

  func testAnExtensionInstalledOnOneMacInstallsOnTheOtherAsItIsInEachProfile() async throws {
    let work = workProfile()
    let personal = BrowserProfile.personalID
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    a.extensions!.setOn(darkReader, false, inProfiles: [personal])
    a.extensions!.setPinned(darkReader, inProfile: work.id, pinned: true)
    b.useExtensions()
    try await a.start()
    try await b.start()
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "profiles", "mixed: older builds keep their own")
    XCTAssertEqual(row(darkReader)?.fields[field(work.id)] as? String, "pinned")
    XCTAssertEqual(b.extensions!.syncedInstallsWanted, [darkReader])
    b.installWanted()
    await noted()
    try await b.round()
    XCTAssertFalse(b.extensions!.isOn(darkReader, inProfile: personal))
    XCTAssertTrue(b.extensions!.isPinned(darkReader, inProfile: work.id))
    // Installed later on A: B gets it too.
    a.install(grammarly, "Grammarly")
    await noted()
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.extensions!.syncedInstallsWanted, [grammarly])
  }

  /// A profile deleted on one Mac: its field goes null and stays so, though the other Mac kept the account's state for it
  /// without the extension installed (its account entry, which it would otherwise send back over the null).
  func testADeletedProfilesStateDoesntComeBackFromAMacWithoutTheExtension() async throws {
    let work = workProfile()
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    a.extensions!.setPinned(darkReader, inProfile: work.id, pinned: true)
    b.useExtensions()
    try await a.start()
    try await b.start()
    try await b.round()
    XCTAssertEqual(b.extensions!.settings.account[darkReader]?.profiles[work.id.uuidString], .pinned, "B keeps the account's")
    a.library.removeProfile(work.id)
    await noted()
    for mac in [a!, b!, a!, b!] { try await mac.round() }
    XCTAssertTrue(b.library.deletedProfileIDs.contains(work.id), "deleted on B too")
    XCTAssertTrue(row(darkReader)?.fields[field(work.id)] is NSNull, "its field goes")
    XCTAssertNil(b.extensions!.settings.account[darkReader]?.profiles[work.id.uuidString], "B lets it go")
    // A later change goes up without it, from either Mac.
    a.extensions!.setOn(darkReader, false, inProfiles: [BrowserProfile.personalID])
    await noted()
    for mac in [a!, b!, a!, b!] { try await mac.round() }
    XCTAssertTrue(row(darkReader)?.fields[field(work.id)] is NSNull, "and stays null")
    XCTAssertFalse(a.live.state.hasPending)
    XCTAssertFalse(b.live.state.hasPending)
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

  /// Each Mac's change in a profile stays: A turns it off in Work, B (before hearing of it) pins it in Personal; a profile
  /// made on B after copies Personal's state and goes up.
  func testTwoMacsChangingItInDifferentProfilesBothKeepTheirs() async throws {
    let work = workProfile()
    let personal = BrowserProfile.personalID
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    try await a.round()
    XCTAssertNotNil(b.library.profile(withID: work.id), "the profile is B's too")
    a.extensions!.setOn(darkReader, false, inProfiles: [work.id])
    b.extensions!.setPinned(darkReader, inProfile: personal, pinned: true)
    await noted()
    try await a.round()
    try await b.round()
    try await a.round()
    for mac in [a!, b!] {
      XCTAssertEqual(mac.extensions!.state(darkReader, inProfile: work.id), .off, mac.deviceID)
      XCTAssertEqual(mac.extensions!.state(darkReader, inProfile: personal), .pinned, mac.deviceID)
    }
    let client = BrowserProfile(name: "Client", color: .blue)
    b.library.addProfile(client)
    await noted()
    try await b.round()
    try await a.round()
    XCTAssertEqual(row(darkReader)?.fields[field(client.id)] as? String, "pinned", "a new profile starts with Personal's")
    XCTAssertEqual(a.extensions!.state(darkReader, inProfile: client.id), .pinned, "and A takes it with the profile")
    XCTAssertFalse(a.live.state.hasPending)
    XCTAssertFalse(b.live.state.hasPending, "what came down isn't sent back")
  }

  /// An older build's record (no profile fields) is taken as profiles' states, and this Mac's profiles go up over it;
  /// once it has them, an older build's `on` or `pinned` changes nothing here and isn't sent back over.
  func testAnOlderBuildsRecordMapsToProfilesAndItsLaterOnIsHeld() async throws {
    let work = workProfile()
    let personal = BrowserProfile.personalID
    let ws = Fixture.workspace("Work", in: a.library)
    ws.profileID = work.id
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await a.round()
    // The older build's own record: made over a tombstone (an uninstall there, then an install), so it has only its fields.
    server.injectDelete(LiveSyncRecords.webext, darkReader, device: "older-build", at: a.clock * 1000 + 9_000)
    server.inject(LiveSyncRecords.webext, darkReader, device: "older-build", create: true,
                  fields: ["name": "Dark Reader", "on": "workspaces", "pinned": false, LiveSyncRecords.workspaceField(ws.id.uuidString)!: "pinned"],
                  at: a.clock * 1000 + 10_000)
    XCTAssertNil(row(darkReader)?.fields[field(personal)], "no profile fields on the older build's record")
    try await a.round()
    XCTAssertEqual(a.extensions!.state(darkReader, inProfile: work.id), .pinned, "its workspace's profile")
    XCTAssertEqual(a.extensions!.state(darkReader, inProfile: personal), .off, "off in the others")
    try await a.round()
    XCTAssertEqual(row(darkReader)?.fields[field(work.id)] as? String, "pinned", "the record gets its profiles")
    XCTAssertEqual(row(darkReader)?.fields[field(personal)] as? String, "off")
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "profiles")
    XCTAssertTrue(row(darkReader)?.fields[LiveSyncRecords.workspaceField(ws.id.uuidString)!] is NSNull, "the workspace's field goes")
    // The older build then pins it everywhere: the profiles decide; this Mac keeps its own and doesn't send "profiles" back.
    server.inject(LiveSyncRecords.webext, darkReader, device: "older-build", fields: ["on": "everywhere", "pinned": true],
                  at: a.clock * 1000 + 20_000)
    try await a.round()
    try await a.round()
    XCTAssertEqual(a.extensions!.state(darkReader, inProfile: personal), .off)
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "everywhere", "not sent back over the older build's")
    XCTAssertFalse(a.live.state.hasPending)
    // A real change here still goes.
    a.extensions!.setOn(darkReader, true, inProfiles: [personal])
    await noted()
    try await a.round()
    XCTAssertEqual(row(darkReader)?.fields[field(personal)] as? String, "on")
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "everywhere")
  }

  /// B updates to this build after it applied the account's rows as workspaces' places (`v42-extension-profiles` marks them
  /// unapplied again): the account's states win over B's own migrated ones.
  func testAMacThatUpdatesTakesTheAccountsRowsAgainAsProfiles() async throws {
    let work = workProfile()
    let personal = BrowserProfile.personalID
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    a.extensions!.setOn(darkReader, false, inProfiles: [personal])
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    try await b.round()
    // B's own states drift (an earlier build's migration, say), then the update's migration marks the rows unapplied.
    b.followsExtensionStates = false
    b.library.extensionStates[darkReader, personal] = .pinned
    b.library.extensionStates[darkReader, work.id] = .off
    try await b.database.writer.write { db in try AppDatabase.applyLearnedRecords(db, keys: AppDatabase.webextRecordKeys) }
    try await b.relaunch()
    try await b.round()
    try await a.round()
    for mac in [a!, b!] {
      XCTAssertEqual(mac.extensions!.state(darkReader, inProfile: personal), .off, "\(mac.deviceID): the account's in Personal")
      XCTAssertEqual(mac.extensions!.state(darkReader, inProfile: work.id), .on, "\(mac.deviceID): and in Work")
    }
  }

  /// An older build ran on B's data after B updated, and took in A's newer states: it marks the row applied, with nowhere
  /// to keep its profile fields. Back on this build, the rows of the sets that build didn't know are applied again
  /// (`LiveSyncLedger.applyLearnedAgain`, `v42-extension-profiles`'s), so B ends on A's newer states and sends nothing
  /// back over them.
  func testAMacBackFromAnOlderBuildTakesTheAccountsNewerStates() async throws {
    let work = workProfile()
    let personal = BrowserProfile.personalID
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    a.extensions!.setOn(darkReader, false, inProfiles: [personal])
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    try await b.round()
    XCTAssertEqual(b.extensions!.state(darkReader, inProfile: personal), .off, "B on the account's states")

    // The older build on B's data: it knows the sets before v42's, and takes A's change in.
    b.extensionsOlderBuild = true
    b.learnedRecords = AppDatabase.learnedRecordSets.firstIndex(of: AppDatabase.webextRecordKeys)!
    try await b.relaunch()
    a.extensions!.setPinned(darkReader, inProfile: personal, pinned: true)
    a.extensions!.setOn(darkReader, false, inProfiles: [work.id])
    await noted()
    try await a.round()
    try await b.round()
    // It applies the row as it knows it (workspaces' places) and marks it applied.
    try await b.database.writer.write { db in
      try db.execute(sql: "UPDATE liveRecord SET unapplied = 0, shown = NULL WHERE \(AppDatabase.webextRecordKeys)")
    }

    b.extensionsOlderBuild = false
    b.learnedRecords = nil
    try await b.relaunch()
    try await b.round()
    try await a.round()
    XCTAssertEqual(b.extensions!.state(darkReader, inProfile: personal), .pinned, "B takes A's newer states")
    XCTAssertEqual(b.extensions!.state(darkReader, inProfile: work.id), .off)
    XCTAssertEqual(row(darkReader)?.fields[field(personal)] as? String, "pinned", "not sent back over them")
    XCTAssertEqual(row(darkReader)?.fields[field(work.id)] as? String, "off")
    XCTAssertEqual(a.extensions!.state(darkReader, inProfile: personal), .pinned)
    XCTAssertFalse(b.live.state.hasPending)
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

  /// Another Mac's change, taken in and not applied yet when this Mac's extensions are looked at again: it isn't taken
  /// for this Mac's, so it isn't sent back.
  func testAnotherMacsChangeTakenInButNotAppliedYetIsntSentBack() async throws {
    let work = workProfile()
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    try await a.start()
    try await b.start()
    try await a.round()
    try await b.round()
    a.extensions!.setPinned(darkReader, inProfile: work.id, pinned: true)
    await noted()
    try await a.round()
    // A row after it, so B's pull goes on to another page once it has A's.
    _ = Fixture.workspace("Later", in: a.library)
    try await a.round()
    let refreshed = try await refreshingMidPull(b, once: [key(darkReader)])
    XCTAssertTrue(refreshed, "B's extensions looked at again between taking A's row and applying it")
    XCTAssertTrue(b.extensions!.isPinned(darkReader, inProfile: work.id), "A's change applied on B")
    try await b.round()
    XCTAssertEqual(row(darkReader)?.fields[field(work.id)] as? String, "pinned", "A's change stays the account's")
    try await a.round()
    XCTAssertTrue(a.extensions!.isPinned(darkReader, inProfile: work.id), "and A's")
  }

  /// An extension this Mac doesn't take (unpacked here under the same id) keeps the account's row as it is: another
  /// Mac's change taken in mid-pull isn't sent back as this Mac's (newer than it is), so that Mac's later change still
  /// wins; and a record new to this Mac (one it never showed) isn't emptied or deleted meanwhile.
  func testAnExtensionThisMacDoesntTakeDoesntSendBackAnotherMacsChangeTakenInMidPull() async throws {
    a.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader")])
    b.useExtensions([LiveMac.storeExtension(darkReader, "Dark Reader", unpacked: true)])
    try await a.start()
    try await b.start()
    try await a.round()
    try await b.round()
    a.extensions!.setOn(darkReader, false, inProfiles: a.extensions!.profileIDs)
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
    a.extensions!.setOn(darkReader, true, inProfiles: a.extensions!.profileIDs)
    await noted()
    try await a.round()
    try await b.round()
    XCTAssertEqual(row(darkReader)?.fields["on"] as? String, "everywhere", "A's later change stays the account's")
    XCTAssertNil(row(grammarly)?.deletedAt, "the record new to B isn't deleted")
    XCTAssertEqual(row(grammarly)?.fields as NSDictionary?, grammarlyRow.fields as NSDictionary, "nor changed")
    XCTAssertEqual(b.extensions!.syncedInstallsWanted, [grammarly], "B takes it in as the account's")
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
