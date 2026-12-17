import XCTest
@testable import DewCore

/// Each account's data in a folder of its own (`AccountDataFolders`, `AccountData`): moving the data from before
/// accounts had their own, choosing the folder at launch, and placing sessions.
@MainActor
final class AccountDataTests: XCTestCase {
  private var root: URL!
  private var folders: AccountDataFolders!
  private let fm = FileManager.default

  override func setUp() async throws {
    root = fm.temporaryDirectory.appendingPathComponent("account-data-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    folders = AccountDataFolders(root: root)
  }

  override func tearDown() async throws {
    try? fm.removeItem(at: root)
  }

  private func write(_ path: String, _ text: String = "x", in base: URL? = nil) throws {
    let url = (base ?? root).appendingPathComponent(path)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  private func read(_ path: String, in base: URL) -> String? {
    (try? Data(contentsOf: base.appendingPathComponent(path))).flatMap { String(data: $0, encoding: .utf8) }
  }

  /// The account's cookie store, where the engine opens it (`Accounts/Chromium/<folder>/Cookies`).
  private func websiteCookies(_ data: AccountData) -> String? {
    read("\(data.folderName)/Cookies", in: folders.websiteDataDirectory)
  }

  /// A Mac from before accounts had their own data: everything in the root.
  private func writeLegacyProfile() throws {
    try write("Dew.sqlite", "library")
    try write("Chromium/Default/Cookies", "cookies")
    try write("Favicons/a.png")
    try write("onboarding.json", "{}")
    try write("Dew.lock", "")
    try write(AccountDataFolders.tokenFileName, "dew_old")
  }

  private func session(_ token: String, cached: String? = nil) -> AccountDataFolders.StoredSession {
    .init(tokenDigest: AccountDataFolders.digest(token: token), cachedAccountID: cached, cachedEmail: cached.map { "\($0)@x.com" })
  }

  /// One launch: prepare, then choose (as `AccountDataWiring.open`). `skipped`: Skip for now was chosen on this Mac (as
  /// the Mac's settings kept it before it was kept per folder).
  private func launch(_ session: AccountDataFolders.StoredSession?, settings: [String: Any]? = nil, skipped: Bool = false) throws -> AccountData {
    var registry = try folders.prepare(machineSettings: settings)
    let folder = try folders.folderForLaunch(session, registry: &registry)
    folders.markUsedWithoutAccount(&registry, skippedKey: "signInSkipped", skippedOnMac: skipped)
    return AccountData(folders: folders, folder: folder)
  }

  // MARK: Moving the data from before accounts

  func testFreshMacOpensOneEmptyFolderNoAccountHas() throws {
    let first = try launch(nil)
    XCTAssertNil(first.ownerID)
    XCTAssertEqual(folders.loadRegistry()?.folder(named: first.folderName)?.fromBeforeAccounts, false)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: first.folder.path), [])
    let again = try launch(nil)
    XCTAssertEqual(again.folderName, first.folderName, "signed out twice: the same folder, not a new one each launch")
    XCTAssertEqual(folders.loadRegistry()?.folders.count, 1)
  }

  /// `dew` command line control keeps its files in the root, the Mac's whoever is signed in: neither the first division
  /// nor a later launch's sweep takes them (put in `Left over/`, the agents' "Always allow" answers would go with
  /// them). What a build from before accounts writes there is still put aside; an item this build doesn't know (a newer
  /// Dew's) stays.
  func testTheCommandLineControlsFilesStayInTheRoot() throws {
    try writeLegacyProfile()
    let control = [AgentGrantStore.fileName, DewWire.catalogFileName, DewWire.socketName,
                   AnalyticsClient.queueFileName] + AgentGrantStore.sealFileNames.sorted()
    for name in control { try write(name, "kept") }
    // Dew's own build's agent items (outside agents' presses, No project chats' folders) and the skill's copies and
    // backups: the Mac's in every build, so a build without them doesn't move them into an account.
    let extraItems = (AccountDataFolders.agentItemNames + [DewAgentGuide.skillCopyFolder, DewAgentGuide.agentBackupsFolder])
      .map { "\($0)/kept.txt" }
    for item in extraItems { try write(item, "kept") }
    let data = try launch(nil)
    XCTAssertEqual(read("Dew.sqlite", in: data.folder), "library", "the account's data moved")
    for name in control {
      XCTAssertEqual(read(name, in: root), "kept", "\(name) stays in the root at the first division")
      XCTAssertNil(read(name, in: data.folder), "and isn't the account's")
    }
    // Later launches: the files Dew writes there again stay, and so does an item this build doesn't know; what a build
    // from before accounts wrote there goes to `Left over/`.
    try write(AgentGrantStore.fileName, "always allow")
    try write("newer-dew.json", "a newer Dew's")
    try write("hints.json", "from before accounts")
    try write("DewAgent/memory.md", "from before accounts, renamed at launch")
    try write("older-dew.token", "an older build's sign-in")
    _ = try launch(nil)
    _ = try launch(nil)
    XCTAssertEqual(read(AgentGrantStore.fileName, in: root), "always allow")
    XCTAssertEqual(read(DewWire.catalogFileName, in: root), "kept")
    XCTAssertEqual(read(DewWire.socketName, in: root), "kept")
    for item in extraItems { XCTAssertEqual(read(item, in: root), "kept", "\(item) stays where Dew's own build looks for it") }
    XCTAssertEqual(read("newer-dew.json", in: root), "a newer Dew's", "an item this build doesn't know stays")
    XCTAssertNil(read("hints.json", in: root), "an older build's file is put aside")
    XCTAssertEqual(read("older-dew.token", in: root), "an older build's sign-in", "an item not on the list stays")
    let aside = try fm.contentsOfDirectory(at: root.appendingPathComponent(AccountDataFolders.leftOverDirectoryName),
                                           includingPropertiesForKeys: nil)
    XCTAssertEqual(aside.count, 1, "one Left over folder, for the older build's files only")
    XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: aside[0].path)), ["hints.json", "DewAgent"])
  }

  /// The newer-engine data guard's marker is the Mac's: neither the first division nor a later launch's sweep takes it,
  /// or an older Dew would open data a newer engine upgraded without ever seeing it.
  func testTheEngineMarkerStaysInTheRoot() throws {
    try writeLegacyProfile()
    let marker = #"{"chromiumMajor": 158}"#
    try write(EngineDataMarker.fileName, marker)
    let data = try launch(nil)
    XCTAssertEqual(read(EngineDataMarker.fileName, in: root), marker, "stays at the first division")
    XCTAssertNil(read(EngineDataMarker.fileName, in: data.folder), "and isn't the account's")
    _ = try launch(nil)
    XCTAssertEqual(read(EngineDataMarker.fileName, in: root), marker, "and at later launches")
    XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent(AccountDataFolders.leftOverDirectoryName).path),
                   "nothing put aside")
    XCTAssertEqual(EngineDataMarker.decide(markerData: EngineDataMarker.read(in: root), engineMajor: 156),
                   .refuse(dataMajor: 158, engineMajor: 156))
  }

  /// The data format's marker is in `Accounts/`, which every build since accounts got folders keeps and reads only folders
  /// in: no launch's sweep takes it, and it's no account's folder.
  func testTheDataFormatMarkerStaysInAccounts() throws {
    try writeLegacyProfile()
    _ = try launch(nil)
    let marker = DataFormatMarker(dataFormat: 9, raisedByBuild: 900)
    XCTAssertEqual(marker.raise(inAccounts: folders.accountsDirectory), .raised)
    let before = folders.loadRegistry()?.folders.map(\.name)
    _ = try launch(nil)
    _ = try launch(nil)
    XCTAssertEqual(DataFormatMarker.decide(markerData: DataFormatMarker.read(dataRoot: root), current: 1), .refuse(marker))
    XCTAssertEqual(folders.loadRegistry()?.folders.map(\.name), before, "not taken for an account's folder")
  }

  /// The registry saved by an older Dew keeps what a newer one wrote in it; one it can't read at all is set aside.
  func testTheRegistryKeepsWhatANewerDewWroteInIt() throws {
    try writeLegacyProfile()
    let data = try launch(nil)
    let url = folders.registryURL
    func object() throws -> [String: JSONValue] { try XCTUnwrap(JSONValue.decode(Data(contentsOf: url))?.object) }
    var stored = try object()
    stored["newerKey"] = "kept"
    var list = try XCTUnwrap(stored["folders"]?.array)
    var first = try XCTUnwrap(list[0].object)
    first["newerFolderKey"] = 1
    list[0] = .object(first)
    stored["folders"] = .array(list)
    try JSONEncoder().encode(JSONValue.object(stored)).write(to: url)
    _ = try launch(nil)
    let registry = try XCTUnwrap(folders.loadRegistry())
    try folders.save(registry)
    XCTAssertEqual(try object()["newerKey"], "kept")
    XCTAssertEqual(try object()["folders"]?.array?.first?["newerFolderKey"], 1)
    XCTAssertEqual(try object()["folders"]?.array?.first?["name"], .string(data.folderName))

    try Data("not json".utf8).write(to: url)
    try folders.save(registry)
    let aside = try fm.contentsOfDirectory(atPath: folders.accountsDirectory.path).filter { $0.hasPrefix("accounts.json.unreadable-") }
    XCTAssertEqual(aside.count, 1, "set aside, not written over")
    XCTAssertEqual(folders.loadRegistry(), registry)
  }

  func testDataFromBeforeAccountsMovesIntoAFolderAndTheMacsFilesStay() throws {
    try writeLegacyProfile()
    let data = try launch(nil, settings: ["preferredColorScheme": "dark", "dewAgentModel": "default"])
    XCTAssertEqual(folders.loadRegistry()?.folder(named: data.folderName)?.fromBeforeAccounts, true)
    XCTAssertNil(data.ownerID)
    XCTAssertEqual(read("Dew.sqlite", in: data.folder), "library")
    XCTAssertEqual(websiteCookies(data), "cookies")
    XCTAssertTrue(fm.fileExists(atPath: data.folder.appendingPathComponent("Favicons/a.png").path))
    XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: root.path)), ["Accounts", "Dew.lock", AccountDataFolders.tokenFileName])
    // The Mac's settings went with the data, for the account that takes it.
    let settings = UserDefaults(suiteName: data.settingsSuiteName)
    XCTAssertEqual(settings?.string(forKey: "preferredColorScheme"), "dark")
    XCTAssertEqual(settings?.string(forKey: "dewAgentModel"), "default")
  }

  func testAnInterruptedMoveIsFinishedIntoTheSameFolder() throws {
    try writeLegacyProfile()
    // A launch that crashed after moving the database only.
    let name = UUID().uuidString
    var registry = AccountDataFolders.Registry()
    registry.folders = [.init(name: name, fromBeforeAccounts: true, state: .moving)]
    try folders.save(registry)
    try fm.createDirectory(at: folders.folderURL(name), withIntermediateDirectories: true)
    try fm.moveItem(at: root.appendingPathComponent("Dew.sqlite"), to: folders.folderURL(name).appendingPathComponent("Dew.sqlite"))

    let data = try launch(nil)
    XCTAssertEqual(data.folderName, name)
    XCTAssertEqual(read("Dew.sqlite", in: data.folder), "library")
    XCTAssertEqual(websiteCookies(data), "cookies")
    XCTAssertEqual(folders.loadRegistry()?.folders.map(\.state), [.ready])
  }

  func testTheAccountSignedInWhenTheUpdateFirstRunsTakesTheData() throws {
    try writeLegacyProfile()
    let data = try launch(session("dew_ann", cached: "ann"))
    XCTAssertEqual(data.ownerID, "ann")
    XCTAssertEqual(read("Dew.sqlite", in: data.folder), "library")
    XCTAssertEqual(folders.loadRegistry()?.signedIn?.accountID, "ann")
    // The folder says whose it is.
    XCTAssertNotNil(read("account.json", in: data.folder)?.range(of: "ann"))
    // The next launch with the same session opens it again.
    XCTAssertEqual(try launch(session("dew_ann")).folderName, data.folderName)
  }

  func testSignedOutAtTheUpdateTheFirstAccountToSignInTakesTheData() throws {
    try writeLegacyProfile()
    let data = try launch(nil)
    XCTAssertEqual(data.place(accountID: "bob", email: "bob@x.com", token: "dew_bob"), .here)
    XCTAssertEqual(data.ownerID, "bob")
        let next = try launch(session("dew_bob"))
    XCTAssertEqual(next.folderName, data.folderName)
    XCTAssertEqual(read("Dew.sqlite", in: next.folder), "library")
  }

  // MARK: Accounts kept apart

  func testAnotherAccountGetsItsOwnEmptyFolderAndTheFirstKeepsItsData() throws {
    try writeLegacyProfile()
    let ann = try launch(session("dew_ann", cached: "ann"))
    try write("history.txt", "ann's", in: ann.folder)

    XCTAssertEqual(ann.place(accountID: "bob", email: "bob@x.com", token: "dew_bob"), .elsewhere)
    XCTAssertEqual(ann.ownerID, "ann", "nothing of ann's is given to bob")
    XCTAssertEqual(folders.loadRegistry()?.signedIn?.accountID, "bob")

    let bob = try launch(session("dew_bob", cached: "bob"))
    XCTAssertEqual(bob.ownerID, "bob")
    XCTAssertNotEqual(bob.folderName, ann.folderName)
    XCTAssertNil(read("Dew.sqlite", in: bob.folder), "a new account starts empty")
    XCTAssertEqual(read("history.txt", in: ann.folder), "ann's")

    // Back to ann: her folder, as she left it.
    XCTAssertEqual(bob.place(accountID: "ann", email: "ann@x.com", token: "dew_ann2"), .elsewhere)
    let annAgain = try launch(session("dew_ann2"))
    XCTAssertEqual(annAgain.folderName, ann.folderName)
    XCTAssertEqual(read("Dew.sqlite", in: annAgain.folder), "library")
  }

  func testSignedOutLaunchOpensNoAccountsData() throws {
    try writeLegacyProfile()
    let ann = try launch(session("dew_ann", cached: "ann"))
    ann.signedOut(byUser: true)
    XCTAssertNil(folders.loadRegistry()?.signedIn)
    let out = try launch(nil)
    XCTAssertNil(out.ownerID)
    XCTAssertNotEqual(out.folderName, ann.folderName)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: out.folder.path), [])
    // Ann signs back in from there: her own folder, in a launch of its own.
    XCTAssertEqual(out.place(accountID: "ann", email: "ann@x.com", token: "dew_ann3"), .elsewhere)
    XCTAssertNil(out.ownerID, "the empty folder stays no one's")
    XCTAssertEqual(try launch(session("dew_ann3")).folderName, ann.folderName)
  }

  func testAnUnknownSessionAfterTheMacWasDividedOpensNoAccountsData() throws {
    try writeLegacyProfile()
    let ann = try launch(session("dew_ann", cached: "ann"))
    // A token no launch recorded (saved by a launch that crashed before saying whose it was): the cached profile isn't
    // trusted any more; the check-in places the session.
    let unknown = try launch(session("dew_other", cached: "ann"))
    XCTAssertNil(unknown.ownerID)
    XCTAssertNotEqual(unknown.folderName, ann.folderName)
  }

  func testAFolderIsNeverGivenToASecondAccount() throws {
    let data = try launch(nil)
    XCTAssertEqual(data.place(accountID: "ann", email: "ann@x.com", token: "dew_ann"), .here)
    var registry = try XCTUnwrap(folders.loadRegistry())
    XCTAssertThrowsError(try folders.claim(data.folderName, accountID: "bob", email: "bob@x.com", registry: &registry))
    XCTAssertEqual(data.place(accountID: "bob", email: "bob@x.com", token: "dew_bob"), .elsewhere)
  }

  func testALostRegistryIsRebuiltFromTheFolders() throws {
    try writeLegacyProfile()
    let ann = try launch(session("dew_ann", cached: "ann"))
    _ = ann.place(accountID: "bob", email: "bob@x.com", token: "dew_bob")
    let bob = try launch(session("dew_bob"))
    try fm.removeItem(at: folders.registryURL)

    let registry = try folders.prepare()
    XCTAssertEqual(registry.folder(of: "ann")?.name, ann.folderName)
    XCTAssertEqual(registry.folder(of: "bob")?.name, bob.folderName)
    // Who was signed in is lost with it: the session is no one's until its check-in places it.
    XCTAssertNil(try launch(session("dew_bob")).ownerID)
  }

  func testUnclaimedFolderStaysNoOnesWhenTheAccountHasOneAlready() throws {
    let ann = try launch(session("dew_ann", cached: "ann"))
    XCTAssertEqual(ann.ownerID, "ann")
    let out = try launch(nil)
    XCTAssertEqual(out.place(accountID: "ann", email: "ann@x.com", token: "dew_ann"), .elsewhere)
    XCTAssertNil(out.ownerID)
  }

  // MARK: Moving the data into account folders

  func testTheRootIsMovedOnceAndWhatItGetsLaterIsPutAsideNotGivenAFolder() throws {
    try writeLegacyProfile()
    let ann = try launch(session("dew_ann", cached: "ann"))
    XCTAssertEqual(folders.loadRegistry()?.dividedRoot, true)
    // Something written to the root after the move (only a build without accounts of their own would).
    try write("WorkspaceIcons/ws.png", "ann's icon")
    let again = try launch(session("dew_ann"))
    XCTAssertEqual(again.folderName, ann.folderName)
    XCTAssertEqual(folders.loadRegistry()?.folders.count, 1, "no new folder for it")
    XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("WorkspaceIcons").path))
    let aside = try XCTUnwrap(try fm.contentsOfDirectory(at: root.appendingPathComponent("Left over"), includingPropertiesForKeys: nil).first)
    XCTAssertEqual(read("WorkspaceIcons/ws.png", in: aside), "ann's icon")
    // Signed out, the next account gets an empty folder, not the file.
    let out = try launch(nil)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: out.folder.path), [])
  }

  func testAFreshMacIsDividedFromTheStart() throws {
    _ = try launch(nil)
    try write("Dew.sqlite", "written by an older build")
    let again = try launch(nil)
    XCTAssertNil(read("Dew.sqlite", in: again.folder), "not taken as the Mac's data from before accounts")
    XCTAssertEqual(folders.loadRegistry()?.folders.count, 1)
  }

  func testAnItemThatWontMoveDoesntStopTheLaunch() throws {
    try writeLegacyProfile()
    try write("Stubborn.txt", "kept")
    let stubborn = root.appendingPathComponent("Stubborn.txt")
    try fm.setAttributes([.immutable: true], ofItemAtPath: stubborn.path)
    defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: stubborn.path) }
    let data = try launch(session("dew_ann", cached: "ann"))
    XCTAssertEqual(read("Dew.sqlite", in: data.folder), "library", "everything else moved")
    XCTAssertEqual(read("Stubborn.txt", in: data.folder), "kept", "a locked file is copied into the account's folder")
    XCTAssertEqual(read("Stubborn.txt", in: root), "kept", "and left where it was")
    XCTAssertEqual(try launch(session("dew_ann")).folderName, data.folderName, "and the next launch opens too")
  }

  func testAnUnwritableRegistryPlacesNoSession() throws {
    try writeLegacyProfile()
    let ann = try launch(session("dew_ann", cached: "ann"))
    let free = try launch(nil)
    let accounts = folders.accountsDirectory
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: accounts.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: accounts.path) }
    // Another account on ann's data, or a new one on the empty folder: neither here nor a relaunch.
    XCTAssertEqual(ann.place(accountID: "bob", email: "bob@x.com", token: "dew_bob"), .unavailable)
    XCTAssertEqual(free.place(accountID: "cat", email: "cat@x.com", token: "dew_cat"), .unavailable)
    XCTAssertNil(free.ownerID, "the folder isn't the account's")
    XCTAssertNil(read("account.json", in: free.folder), "and doesn't say it is")
    // Its own data still runs here.
    XCTAssertEqual(ann.place(accountID: "ann", email: "ann@x.com", token: "dew_ann"), .here)
    XCTAssertNil(folders.loadRegistry()?.signedIn, "nothing was recorded (the signed-out launch had cleared it)")
  }

  func testCustomIconsFollowTheDataIntoTheAccountFolder() throws {
    try write("WorkspaceIcons/ws.png", "icon")
    try writeLegacyProfile()
    let library = BrowserLibrary()
    let moved = Fixture.workspace("Moved", in: library)
    moved.iconURL = root.appendingPathComponent("WorkspaceIcons/ws.png")
    // Saved by a dev copy in another profile's root: copied here.
    let elsewhere = fm.temporaryDirectory.appendingPathComponent("other-root-\(UUID().uuidString)/WorkspaceIcons/dev.png")
    try write(elsewhere.lastPathComponent, "dev icon", in: elsewhere.deletingLastPathComponent())
    defer { try? fm.removeItem(at: elsewhere.deletingLastPathComponent().deletingLastPathComponent()) }
    let copied = Fixture.workspace("Copied", in: library)
    copied.iconURL = elsewhere
    let emoji = Fixture.workspace("Emoji", in: library)
    let web = Fixture.workspace("Web", in: library)
    web.iconURL = URL(string: "https://example.com/icon.png")

    let data = try launch(session("dew_ann", cached: "ann"))
    XCTAssertEqual(WorkspaceIconFiles.relocate([moved, copied, emoji, web], to: data.folder), 2)
    let icons = WorkspaceIconFiles.directory(in: data.folder)
    XCTAssertEqual(moved.iconURL, icons.appendingPathComponent("ws.png"))
    XCTAssertEqual(read("ws.png", in: icons), "icon")
    XCTAssertEqual(copied.iconURL, icons.appendingPathComponent("dev.png"))
    XCTAssertEqual(read("dev.png", in: icons), "dev icon")
    XCTAssertNil(emoji.iconURL)
    XCTAssertEqual(web.iconURL?.absoluteString, "https://example.com/icon.png")
    XCTAssertEqual(WorkspaceIconFiles.relocate([moved, copied], to: data.folder), 0, "once")
  }

  // MARK: Unplaced sessions and interrupted moves

  func testAFolderAnUnplacedSessionUsedIsNeverGivenToAnotherAccount() throws {
    try writeLegacyProfile()
    let ann = try launch(session("dew_ann", cached: "ann"))
    _ = ann.place(accountID: "bob", email: "bob@x.com", token: "dew_bob")
    let bob = try launch(session("dew_bob"))
    XCTAssertEqual(bob.ownerID, "bob")
    // Bob's session, unrecorded (a crash mid-switch, a lost registry), opens the folder no account has, offline…
    let unplaced = try launch(session("dew_bob_unrecorded"))
    XCTAssertNil(unplaced.ownerID)
    try write("Chromium/Default/Cookies", "bob's logins", in: unplaced.folder)
    XCTAssertEqual(try launch(session("dew_bob_unrecorded")).folderName, unplaced.folderName, "the same session reopens it")
    // …is placed on Bob's own folder later, then Bob logs out.
    XCTAssertEqual(unplaced.place(accountID: "bob", email: "bob@x.com", token: "dew_bob_unrecorded"), .elsewhere)
    unplaced.signedOut(byUser: true)
    // Signed out, then Cat: neither gets the folder Bob's session used.
    let out = try launch(nil)
    XCTAssertNotEqual(out.folderName, unplaced.folderName)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: out.folder.path), [])
    XCTAssertEqual(out.place(accountID: "cat", email: "cat@x.com", token: "dew_cat"), .here)
    XCTAssertNil(websiteCookies(out), "cat never gets bob's logins")
    // Bob's are put aside, not lost.
    let aside = try fm.contentsOfDirectory(at: root.appendingPathComponent("Left over"), includingPropertiesForKeys: nil)
    XCTAssertTrue(aside.contains { read("\(unplaced.folderName)/Chromium/Default/Cookies", in: $0) == "bob's logins" })
  }

  func testAMarkedFolderThatCantBePutAsideIsNeverHandedOut() throws {
    _ = try launch(session("dew_bob", cached: "bob"))
    let unplaced = try launch(session("dew_bob_unrecorded"))
    try write("Chromium/Default/Cookies", "bob's logins", in: unplaced.folder)
    unplaced.signedOut(byUser: true)
    // The root can't take `Left over/` (Accounts/ still can be written).
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
    let cat = try launch(nil)
    XCTAssertNotEqual(cat.folderName, unplaced.folderName)
    XCTAssertEqual(folders.loadRegistry()?.folder(named: unplaced.folderName)?.openedForSession,
                   AccountDataFolders.digest(token: "dew_bob_unrecorded"), "still listed, with its mark")
    let dan = try launch(nil)
    XCTAssertNotEqual(dan.folderName, unplaced.folderName, "the next launch doesn't hand it out either")
    XCTAssertNil(websiteCookies(dan))
    // Once the root can take it again, it's put aside.
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
    _ = try launch(nil)
    XCTAssertNil(folders.loadRegistry()?.folder(named: unplaced.folderName))
    XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("Left over").path))
  }

  func testAnotherSignInOnAFolderAnUnplacedSessionUsedOpensElsewhere() throws {
    _ = try launch(session("dew_ann", cached: "ann"))
    let unplaced = try launch(session("dew_unknown"))
    // The server ended that session; Cat signs in on the card over its folder.
    unplaced.signedOut(byUser: false)
    XCTAssertEqual(unplaced.place(accountID: "cat", email: "cat@x.com", token: "dew_cat"), .elsewhere)
    XCTAssertNil(unplaced.ownerID)
    let cat = try launch(session("dew_cat"))
    XCTAssertEqual(cat.ownerID, "cat")
    XCTAssertNotEqual(cat.folderName, unplaced.folderName)
    // The unplaced session itself, had it been placed, takes its folder.
    let again = try launch(session("dew_other"))
    XCTAssertEqual(again.place(accountID: "dan", email: "dan@x.com", token: "dew_other"), .here)
  }

  func testTheDataFromBeforeAccountsIsntMarkedByAnUnplacedSession() throws {
    try writeLegacyProfile()
    // Signed in at the update, but no cached profile says to whom: the session isn't placed yet.
    let legacy = try launch(session("dew_x"))
    XCTAssertEqual(folders.loadRegistry()?.folder(named: legacy.folderName)?.fromBeforeAccounts, true)
    legacy.signedOut(byUser: false)
    // Signed out next: the data still waits for the first account, as the rule says.
    let out = try launch(nil)
    XCTAssertEqual(out.folderName, legacy.folderName)
    XCTAssertEqual(read("Dew.sqlite", in: out.folder), "library")
  }

  func testAnItemThatCouldntBeMovedGoesOnToItsFolderNotLeftOver() throws {
    try writeLegacyProfile()
    try write("Stuck/inside.txt", "stuck")
    let stuck = root.appendingPathComponent("Stuck")
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: stuck.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path) }
    let data = try launch(session("dew_ann", cached: "ann"))
    guard fm.fileExists(atPath: stuck.path) else { throw XCTSkip("this file system moved an unreadable folder") }
    XCTAssertEqual(folders.loadRegistry()?.folder(named: data.folderName)?.unmovedItems, ["Stuck"])
    _ = try launch(session("dew_ann"))
    XCTAssertTrue(fm.fileExists(atPath: stuck.path), "not put aside while it's on its way to its folder")
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path)
    _ = try launch(session("dew_ann"))
    XCTAssertEqual(read("Stuck/inside.txt", in: data.folder), "stuck", "it reaches the account's folder")
    XCTAssertEqual(folders.loadRegistry()?.folder(named: data.folderName)?.unmovedItems, [])
    XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Left over").path))
  }

  func testALockedDatabaseLogIsCopiedWithTheDatabase() throws {
    try writeLegacyProfile()
    try write("Dew.sqlite-wal", "commits")
    let wal = root.appendingPathComponent("Dew.sqlite-wal")
    try fm.setAttributes([.immutable: true], ofItemAtPath: wal.path)
    defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: wal.path) }
    let data = try launch(session("dew_ann", cached: "ann"))
    XCTAssertEqual(read("Dew.sqlite", in: data.folder), "library")
    XCTAssertEqual(read("Dew.sqlite-wal", in: data.folder), "commits", "the database opens with its log")
  }

  func testARegistryLostMidMoveFinishesTheMoveIntoTheSameFolder() throws {
    try writeLegacyProfile()
    // The move started (the folder, its marker, the database), then the registry was lost.
    let name = UUID().uuidString
    let folder = folders.folderURL(name)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: folder.appendingPathComponent(".moving-from-root"))
    try fm.moveItem(at: root.appendingPathComponent("Dew.sqlite"), to: folder.appendingPathComponent("Dew.sqlite"))

    let data = try launch(session("dew_ann", cached: "ann"))
    XCTAssertEqual(data.folderName, name)
    XCTAssertEqual(read("Dew.sqlite", in: data.folder), "library")
    XCTAssertEqual(websiteCookies(data), "cookies", "the rest followed it, not Left over")
    XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Left over").path))
    XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent(".moving-from-root").path))
  }

  // MARK: Interrupted copies and the Mac's settings

  func testACopyCutShortIsMadeAgainNotOpenedHalfDone() throws {
    try writeLegacyProfile()
    let chromium = root.appendingPathComponent("Chromium")
    // A launch that had to copy the engine's profile (it wouldn't move) was quit midway.
    let name = UUID().uuidString
    var registry = AccountDataFolders.Registry()
    registry.folders = [.init(name: name, fromBeforeAccounts: true, state: .moving)]
    try folders.save(registry)
    try write(".copying-\(name)/Preferences", "half", in: folders.websiteDataDirectory)
    try fm.setAttributes([.immutable: true], ofItemAtPath: chromium.path)
    defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: chromium.path) }

    let data = try launch(session("dew_ann", cached: "ann"))
    XCTAssertEqual(websiteCookies(data), "cookies", "the whole copy, with its cookie store")
    let names = try fm.contentsOfDirectory(atPath: data.folder.path) + fm.contentsOfDirectory(atPath: folders.websiteDataDirectory.path)
    XCTAssertFalse(names.contains { $0.hasPrefix(".copying-") || $0.contains(".from-root-") }, "\(names)")
  }

  func testALaunchWithNothingNewWritesNothing() throws {
    try writeLegacyProfile()
    let ann = try launch(session("dew_ann", cached: "ann"))
    let out = try launch(nil)
    let accounts = folders.accountsDirectory
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: accounts.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: accounts.path) }
    XCTAssertEqual(try launch(nil).folderName, out.folderName, "signed out again: opens without writing")
    _ = ann.place(accountID: "ann", email: "ann@x.com", token: "dew_ann")
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: accounts.path)
    _ = ann.place(accountID: "ann", email: "ann@x.com", token: "dew_ann")
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: accounts.path)
    XCTAssertEqual(try launch(session("dew_ann")).folderName, ann.folderName, "a known session: opens without writing")
  }

  func testTheAccountsSettingsLeaveTheMacsDomainAndTheMacsStay() throws {
    try writeLegacyProfile()
    let path = root.appendingPathComponent("settings.plist").path
    let mac = try XCTUnwrap(UserDefaults(suiteName: path))
    let values: [String: Any] = ["mainWindowFrame": "{{0, 0}, {800, 600}}", "highRefreshRate": true, "downloadsFolder": "/tmp/dl",
                                 "dewAgentModel": "default", "deviceID": "dev", DewAccount.profileDefaultsKey: Data("p".utf8),
                                 "firstLaunchIntroPlayed": true, "SULastCheckTime": 1.0, "crashReports.lastRun": Data("r".utf8),
                                 "crashNote.pending": Data("n".utf8), "permissionGuide.resume": Data("g".utf8), "appIcon": "luna"]
    for (key, value) in values { mac.set(value, forKey: key) }
    mac.synchronize()
    var registry = try folders.prepare(machineSettings: UserDefaults.standard.persistentDomain(forName: path)) { copied, file in
      MachineSettings.removeAccountKeys(copied, from: mac, keptIn: UserDefaults(suiteName: file.standardizedFileURL.path)!)
    }
    let data = AccountData(folders: folders, folder: try folders.folderForLaunch(session("dew_ann", cached: "ann"), registry: &registry))
    let account = try XCTUnwrap(UserDefaults(suiteName: data.settingsSuiteName))
    // Window placement, 120 FPS, the download folder and the rest of the account's: in its folder, gone from the Mac's.
    for key in ["mainWindowFrame", "highRefreshRate", "downloadsFolder", "dewAgentModel"] {
      XCTAssertNotNil(account.object(forKey: key), key)
      XCTAssertNil(mac.object(forKey: key), key)
    }
    // The Mac's own stay.
    for key in ["deviceID", DewAccount.profileDefaultsKey, "firstLaunchIntroPlayed", "SULastCheckTime", "crashReports.lastRun",
                "crashNote.pending", "permissionGuide.resume", "appIcon"] {
      XCTAssertNotNil(mac.object(forKey: key), key)
    }
    XCTAssertEqual(Preferences(defaults: account).highRefreshRate, .on, "120 FPS is read from the account's settings")
  }

  /// Already-divided root skips evaluating the lazy `machineSettings` closure (avoids reading the full macOS defaults
  /// domain on normal launches).
  func testPrepareSkipsMachineSettingsWhenAlreadyDivided() throws {
    try writeLegacyProfile()
    _ = try folders.prepare(machineSettings: ["highRefreshRate": true])
    var evaluated = false
    _ = try folders.prepare(machineSettings: {
      evaluated = true
      return ["highRefreshRate": false]
    }())
    XCTAssertFalse(evaluated, "divided root has no .moving folders, so machineSettings must not be read")
  }

  /// Every key the app reads from the Mac's settings (`machineDefaults`, `AppDelegate.profileDefaults`) is the Mac's:
  /// one that isn't is copied into the account's folder at the move and deleted from where it's read. A new key read
  /// from the Mac's settings goes here and in `MachineSettings.isMachineKey`.
  func testEveryKeyReadFromTheMacsSettingsIsTheMacs() {
    let read = [
      // The sign-in (`DewAccount`, `AccountDataWiring.storedSession`) and the server's name for this Mac (`BackendWiring`).
      DewAccount.profileDefaultsKey, DewAccount.newAccountsDefaultsKey, MachineSettings.deviceIDKey,
      // The first-launch intro and What's new.
      FirstLaunchIntroStore.playedKey, WhatsNewSchedule.lastSeenBuildKey,
      // Crash records and the crash note under the pages.
      CrashReports.lastRunKey, CrashReports.previousRunSummaryKey, CrashNote.pendingKey, CrashNote.actedOnKey,
      // The permission guide's relaunch note, and a browser import waiting on one (`ImportSystem`).
      MachineSettings.permissionResumeKey, "browserImport.pending",
      // Settings › App icon and the picture on Dew's bundle, and Nightly updates (the app's feed, read before any account
      // is open).
      MachineSettings.appIconKey, MachineSettings.appIconOnBundleKey, NightlyUpdates.key, NightlyUpdates.chosenKey,
      // Fix links on this Mac (`FixWatches`, which moves the feed) and Get it early stops the server hasn't heard.
      FixWatches.key, FixLinksStore.stopsKey,
      // Whether WebKit stores were made (`RoutingEngine`, the engine's data calls reach WebKit when they were).
      RoutingEngine.storesUsedKey,
      // The quiet after a Not now to turning on AI agents, and its step (`AgentSwitchGate`).
      AgentSwitchGate.quietUntilKey, AgentSwitchGate.declinedBeforeKey,
      // Analytics' own (`AnalyticsClient`): this Mac's anonymous id, and what it already told.
      AnalyticsClient.Keys.anonymousID, AnalyticsClient.Keys.identifiedAs, AnalyticsClient.Keys.launched,
      AnalyticsClient.Keys.lastBuild, AnalyticsClient.Keys.lastActiveDay,
    ]
    for key in read { XCTAssertTrue(MachineSettings.isMachineKey(key), key) }
    for key in ["mainWindowFrame", "highRefreshRate", "dewAgentModel"] {
      XCTAssertFalse(MachineSettings.isMachineKey(key), "\(key) is the account's")
    }
  }

  // MARK: Website data (one Chromium root, each account's profiles named after its folder)

  /// The engine's root as a Mac before accounts had their own has it (`<root>/Chromium`, `Default` its profile).
  private func writeEngineRootFromBeforeAccounts() throws {
    try write("Chromium/Default/Cookies", "cookies")
    try write("Chromium/Default/Local Storage/leveldb/000003.log", "local storage")
    try write("Chromium/Default/Extensions/abc/1.0_0/manifest.json", "{}")
    try write("Chromium/Default/Preferences", "{\"extensions\":{}}")
    try write("Chromium/Isolated-0123/Cookies", "work logins")
    try write("Chromium/" + AccountDataFolders.mediaOriginsFileName, "media")
    try write("Chromium/Deleted Profiles.plist", "deleted")
    try write("Chromium/Local State", "{\"profile\":{}}")
    try write("Chromium/GrShaderCache/data_0", "shaders")
    try write("Chromium/WidevineCdm/4.10/manifest.json", "{}")
    try write("Chromium/NativeMessagingHosts/com.example.host.json", "the user's own host")
    try write("Chromium/dew-engine.log", "log")
    try fm.createSymbolicLink(atPath: root.appendingPathComponent("Chromium/SingletonLock").path, withDestinationPath: "mac-4242")
    try fm.createSymbolicLink(atPath: root.appendingPathComponent("Chromium/SingletonSocket").path, withDestinationPath: "/tmp/gone/socket")
  }

  /// Everything of `writeEngineRootFromBeforeAccounts`, where this build's engine opens it, once.
  private func assertEngineRootFromBeforeAccountsMoved(_ data: AccountData, file: StaticString = #filePath, line: UInt = #line) throws {
    let web = folders.websiteDataDirectory
    let shared = "\(data.folderName)/"
    XCTAssertEqual(read(shared + "Cookies", in: web), "cookies", "the shared profile is named after the folder", file: file, line: line)
    XCTAssertEqual(read(shared + "Local Storage/leveldb/000003.log", in: web), "local storage", file: file, line: line)
    XCTAssertEqual(read(shared + "Extensions/abc/1.0_0/manifest.json", in: web), "{}", "its extensions go with it", file: file, line: line)
    XCTAssertEqual(read("\(data.folderName).Isolated-0123/Cookies", in: web), "work logins", "a workspace's own profile, prefixed",
                   file: file, line: line)
    XCTAssertEqual(read(shared + AccountDataFolders.mediaOriginsFileName, in: web), "media", "the engine's files about the profiles", file: file, line: line)
    XCTAssertEqual(read(shared + "Deleted Profiles.plist", in: web), "deleted", file: file, line: line)
    // Chromium's Mac-wide files: in the new root as they were, where the engine starts with them.
    XCTAssertEqual(read("Local State", in: web), "{\"profile\":{}}", file: file, line: line)
    XCTAssertEqual(read("GrShaderCache/data_0", in: web), "shaders", file: file, line: line)
    XCTAssertEqual(read("WidevineCdm/4.10/manifest.json", in: web), "{}", file: file, line: line)
    XCTAssertEqual(read("NativeMessagingHosts/com.example.host.json", in: web), "the user's own host", file: file, line: line)
    XCTAssertEqual(read("dew-engine.log", in: web), "log", file: file, line: line)
    // Each once: nothing else, no copy, no stand-in, no process lock carried over.
    XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: web.path)),
                   [data.folderName, "\(data.folderName).Isolated-0123", "Local State", "GrShaderCache", "WidevineCdm",
                    "NativeMessagingHosts", "dew-engine.log"], file: file, line: line)
    XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Chromium").path), "nothing left in the old root", file: file, line: line)
    XCTAssertFalse(fm.fileExists(atPath: data.folder.appendingPathComponent("Chromium").path), "never inside the folder", file: file, line: line)
    XCTAssertEqual(folders.loadRegistry()?.folder(named: data.folderName)?.unmovedItems, [], file: file, line: line)
  }

  func testTheEnginesRootFromBeforeAccountsMovesStraightToTheAccountsProfiles() throws {
    try writeLegacyProfile()
    try writeEngineRootFromBeforeAccounts()
    let data = try launch(session("dew_ann", cached: "ann"))
    XCTAssertEqual(data.ownerID, "ann")
    XCTAssertEqual(read("Dew.sqlite", in: data.folder), "library")
    try assertEngineRootFromBeforeAccountsMoved(data)
    XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Left over").path), "nothing put aside")
    XCTAssertNil(folders.loadRegistry()?.folder(named: AccountDataFolders.websiteDataDirectoryName), "the engine's root is no account folder")
    // The next launches change nothing.
    _ = try launch(session("dew_ann"))
    try assertEngineRootFromBeforeAccountsMoved(data)
  }

  func testAMoveFromBeforeAccountsCutShortCarriesOnWithoutLosingOrDuplicatingAProfile() throws {
    try writeLegacyProfile()
    try writeEngineRootFromBeforeAccounts()
    // A launch that crashed after moving the database, the shared profile and Local State.
    let name = UUID().uuidString
    var registry = AccountDataFolders.Registry()
    registry.folders = [.init(name: name, fromBeforeAccounts: true, state: .moving)]
    try folders.save(registry)
    let folder = folders.folderURL(name)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: folder.appendingPathComponent(".moving-from-root"))
    try fm.createDirectory(at: folders.websiteDataDirectory, withIntermediateDirectories: true)
    try fm.moveItem(at: root.appendingPathComponent("Dew.sqlite"), to: folder.appendingPathComponent("Dew.sqlite"))
    try fm.moveItem(at: root.appendingPathComponent("Chromium/Default"), to: folders.websiteDataDirectory.appendingPathComponent(name))
    try fm.moveItem(at: root.appendingPathComponent("Chromium/Local State"),
                    to: folders.websiteDataDirectory.appendingPathComponent("Local State"))

    let data = try launch(session("dew_ann", cached: "ann"))
    XCTAssertEqual(data.folderName, name, "the same folder")
    XCTAssertEqual(read("Dew.sqlite", in: data.folder), "library")
    try assertEngineRootFromBeforeAccountsMoved(data)
    XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Left over").path), "nothing put aside")
    XCTAssertEqual(folders.loadRegistry()?.folders.map(\.state), [.ready])
  }

  func testAProfileThatCouldntMoveTakesThePlaceOfTheOneMadeMeanwhile() throws {
    try writeLegacyProfile()
    try writeEngineRootFromBeforeAccounts()
    let stuck = root.appendingPathComponent("Chromium/Default")
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: stuck.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path) }
    let data = try launch(session("dew_ann", cached: "ann"))
    guard fm.fileExists(atPath: stuck.path) else { throw XCTSkip("this file system moved an unreadable folder") }
    let web = folders.websiteDataDirectory
    XCTAssertEqual(Set(folders.loadRegistry()?.folder(named: data.folderName)?.unmovedItems ?? []),
                   ["Chromium/Default", "Chromium/Deleted Profiles.plist", "Chromium/" + AccountDataFolders.mediaOriginsFileName],
                   "the engine's files about it wait for it")
    XCTAssertEqual(read("\(data.folderName).Isolated-0123/Cookies", in: web), "work logins", "the rest moved")
    XCTAssertEqual(read("Local State", in: web), "{\"profile\":{}}")
    // The account ran on a profile the engine made, while the root's still couldn't move.
    try write("\(data.folderName)/Cookies", "made meanwhile", in: web)
    _ = try launch(session("dew_ann"))
    XCTAssertEqual(websiteCookies(data), "made meanwhile", "the one in use stays while the root's can't take its place")
    XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("Chromium").path), "not put aside while on its way")
    XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Left over").path))
    // Once it can move, it takes its place, and the one made meanwhile is put aside, not lost.
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path)
    _ = try launch(session("dew_ann"))
    try assertEngineRootFromBeforeAccountsMoved(data)
    let aside = try fm.contentsOfDirectory(at: root.appendingPathComponent("Left over"), includingPropertiesForKeys: nil)
    XCTAssertTrue(aside.contains { read("\(data.folderName)/Chromium/Default/Cookies", in: $0) == "made meanwhile" })
  }

  func testAProfileStagedBeforeACrashTakesItsPlaceAtTheNextLaunch() throws {
    try writeLegacyProfile()
    try writeEngineRootFromBeforeAccounts()
    let stuck = root.appendingPathComponent("Chromium/Isolated-0123")
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: stuck.path)
    let data = try launch(session("dew_ann", cached: "ann"))
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path)
    guard fm.fileExists(atPath: stuck.path) else { throw XCTSkip("this file system moved an unreadable folder") }
    let web = folders.websiteDataDirectory
    try write("\(data.folderName).Isolated-0123/Cookies", "made meanwhile", in: web)
    // A launch staged the root's profile beside the one made meanwhile, then crashed.
    try fm.moveItem(at: stuck, to: web.appendingPathComponent(".staged-\(data.folderName).Isolated-0123"))
    _ = try launch(session("dew_ann"))
    try assertEngineRootFromBeforeAccountsMoved(data)
    let aside = try fm.contentsOfDirectory(at: root.appendingPathComponent("Left over"), includingPropertiesForKeys: nil)
    XCTAssertTrue(aside.contains { read("\(data.folderName)/Chromium/Isolated-0123/Cookies", in: $0) == "made meanwhile" })
  }

  func testAMacWideFileTheEngineWroteMeanwhileStaysAndTheRootsIsPutAside() throws {
    try writeLegacyProfile()
    try write("Chromium/Default/Cookies", "cookies")
    try write("Chromium/Local State", "from before")
    let stuck = root.appendingPathComponent("Chromium/Local State")
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: stuck.path)
    try fm.setAttributes([.immutable: true], ofItemAtPath: stuck.path)
    let data = try launch(session("dew_ann", cached: "ann"))
    try fm.setAttributes([.immutable: false], ofItemAtPath: stuck.path)
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: stuck.path)
    guard folders.loadRegistry()?.folder(named: data.folderName)?.unmovedItems == ["Chromium/Local State"] else {
      throw XCTSkip("this file system moved or copied a locked, unreadable file")
    }
    try write("Local State", "the engine's", in: folders.websiteDataDirectory)
    _ = try launch(session("dew_ann"))
    XCTAssertEqual(read("Local State", in: folders.websiteDataDirectory), "the engine's")
    XCTAssertEqual(websiteCookies(data), "cookies")
    let aside = try fm.contentsOfDirectory(at: root.appendingPathComponent("Left over"), includingPropertiesForKeys: nil)
    XCTAssertTrue(aside.contains { read("Chromium/Local State", in: $0) == "from before" })
    XCTAssertEqual(folders.loadRegistry()?.folder(named: data.folderName)?.unmovedItems, [])
  }

  func testMidSwitchTheRootsWebsiteDataWaitsForTheNextLaunch() throws {
    try writeLegacyProfile()
    try writeEngineRootFromBeforeAccounts()
    let stuck = root.appendingPathComponent("Chromium/Default")
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: stuck.path)
    let data = try launch(session("dew_ann", cached: "ann"))
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path)
    guard fm.fileExists(atPath: stuck.path) else { throw XCTSkip("this file system moved an unreadable folder") }
    try write("\(data.folderName)/Cookies", "made meanwhile", in: folders.websiteDataDirectory)
    // An account switch in this process (the engine runs on its root, with this profile maybe still loaded).
    var switching = folders!
    switching.websiteDataInUse = [data.folderName]
    _ = try switching.prepare()
    XCTAssertEqual(websiteCookies(data), "made meanwhile", "left alone mid-switch")
    XCTAssertTrue(fm.fileExists(atPath: stuck.path))
    _ = try launch(session("dew_ann"))
    try assertEngineRootFromBeforeAccountsMoved(data)
  }

  func testTheEnginesRootIsNeverTakenForAnAccountFolder() throws {
    try write("Accounts/Chromium/Local State", "{}")
    try write("Accounts/Chromium/Default/Preferences", "{}")
    let data = try launch(nil)
    XCTAssertNotEqual(data.folderName, AccountDataFolders.websiteDataDirectoryName)
    XCTAssertFalse(folders.loadRegistry()?.folders.contains { $0.name == AccountDataFolders.websiteDataDirectoryName } ?? false)
    // A lost registry is rebuilt from the account folders alone.
    try fm.removeItem(at: root.appendingPathComponent("Accounts/accounts.json"))
    let rebuilt = try launch(nil)
    XCTAssertEqual(rebuilt.folderName, data.folderName, "the account folder, never the engine's root")
    var registry = AccountDataFolders.Registry()
    folders.reconcile(&registry)
    XCTAssertEqual(registry.folders.map(\.name), [data.folderName])
  }

  func testAFolderJustLetGoOfLeavesItsWebsiteDataForTheNextLaunch() throws {
    let data = try launch(nil)
    let web = folders.websiteDataDirectory
    try write("\(data.folderName)/Cookies", "bob's logins", in: web)
    try write("Local State", "{}", in: web)
    try write("Default/Preferences", "{}", in: web)
    // An account switch just let go of it (Chromium may still have it loaded): the folder goes, its profile stays put.
    var switching = folders!
    switching.websiteDataInUse = [data.folderName]
    XCTAssertTrue(switching.putAside(data.folderName))
    XCTAssertEqual(read("\(data.folderName)/Cookies", in: web), "bob's logins", "left where it is for now")
    _ = try switching.prepare()
    XCTAssertEqual(read("\(data.folderName)/Cookies", in: web), "bob's logins", "not swept while it's in use")
    // The next launch: set aside with the rest of it, a whole profile again; Chromium's own files stay.
    _ = try folders.prepare()
    XCTAssertFalse(fm.fileExists(atPath: web.appendingPathComponent(data.folderName).path))
    let aside = try fm.contentsOfDirectory(at: root.appendingPathComponent("Left over"), includingPropertiesForKeys: nil)
    XCTAssertTrue(aside.contains { read("\(data.folderName)/Chromium/Default/Cookies", in: $0) == "bob's logins" })
    XCTAssertEqual(read("Local State", in: web), "{}")
    XCTAssertEqual(read("Default/Preferences", in: web), "{}")
  }

  func testAFolderPutAsideTakesItsWebsiteDataWithIt() throws {
    let data = try launch(nil)
    let web = folders.websiteDataDirectory
    try write("\(data.folderName)/Cookies", "bob's logins", in: web)
    try write("\(data.folderName).Isolated-7/Cookies", "bob's work", in: web)
    try write("Other/Cookies", "someone else's", in: web)
    XCTAssertTrue(folders.putAside(data.folderName))
    XCTAssertFalse(fm.fileExists(atPath: web.appendingPathComponent(data.folderName).path))
    XCTAssertFalse(fm.fileExists(atPath: web.appendingPathComponent("\(data.folderName).Isolated-7").path))
    XCTAssertEqual(read("Other/Cookies", in: web), "someone else's", "only its own")
    let aside = try fm.contentsOfDirectory(at: root.appendingPathComponent("Left over"), includingPropertiesForKeys: nil)
    XCTAssertTrue(aside.contains { read("\(data.folderName)/Chromium/Default/Cookies", in: $0) == "bob's logins" },
                  "a whole profile again, as the folder was before")
    XCTAssertTrue(aside.contains { read("\(data.folderName)/Chromium/Isolated-7/Cookies", in: $0) == "bob's work" })
  }

  // MARK: The sign-in card's list, and removing an account's data

  func testTheSignInCardListsEachAccountWithDataHereLastUsedFirst() throws {
    let ann = try launch(session("dew_ann", cached: "ann"))
    XCTAssertEqual(ann.place(accountID: "bob", email: "bob@x.com", token: "dew_bob"), .elsewhere)
    let bob = try launch(session("dew_bob"))
    XCTAssertEqual(bob.ownerID, "bob")
    bob.remember(accountID: "bob", name: "  Bob  ", method: .google)
    bob.remember(accountID: "bob", name: "", method: nil)
    bob.remember(accountID: "carol", name: "Carol", method: .email)
    XCTAssertEqual(Set(ann.storedAccounts.map(\.email)), ["bob@x.com", "ann@x.com"])
    let listedBob = try XCTUnwrap(ann.storedAccounts.first { $0.accountID == "bob" })
    XCTAssertEqual(listedBob.name, "Bob", "an empty name later doesn't drop the one kept")
    XCTAssertEqual(listedBob.signInMethod, .google)
    XCTAssertEqual(listedBob.folderName, bob.folderName)
    XCTAssertNil(ann.storedAccounts.first { $0.accountID == "ann" }?.name, "never learned here")
    XCTAssertFalse(ann.storedAccounts.contains { $0.accountID == "carol" }, "no folder here, nothing kept")

    // Ann's session ends on her own data: she was used then.
    XCTAssertNil(folders.loadRegistry()?.folder(of: "ann")?.lastUsed)
    ann.signedOut(byUser: false)
    XCTAssertNotNil(folders.loadRegistry()?.folder(of: "ann")?.lastUsed)
    XCTAssertNil(folders.loadRegistry()?.folder(of: "bob")?.lastUsed)
    // A folder no account has yet isn't an account to sign in to; one whose account was deleted isn't listed.
    let nobody = try launch(nil)
    XCTAssertNil(nobody.ownerID)
    XCTAssertEqual(nobody.storedAccounts.count, 2)
    nobody.accountWasDeleted("bob")
    XCTAssertEqual(nobody.storedAccounts.map(\.accountID), ["ann"])
    XCTAssertTrue(fm.fileExists(atPath: bob.folder.path), "its data stays")
  }

  func testARegistryFromBeforeTheListDecodesWithItsDefaults() throws {
    try write("Accounts/accounts.json", #"{"version":1,"folders":["# +
      #"{"name":"F","accountID":"ann","email":"ann@x.com","state":"ready","created":"2026-11-01T00:00:00Z"},"# +
      #"{"name":"G","accountID":"bob","email":"bob@x.com","state":"ready","created":"2026-10-01T00:00:00Z","lastUsed":"2026-11-20T00:00:00Z"},"# +
      #"{"name":"H","state":"ready","created":"2026-11-25T00:00:00Z"}]}"#)
    let registry = try XCTUnwrap(folders.loadRegistry())
    XCTAssertNil(registry.websiteDataToDelete)
    let folder = try XCTUnwrap(registry.folder(named: "F"))
    XCTAssertFalse(folder.accountDeleted)
    XCTAssertNil(folder.displayName)
    XCTAssertNil(folder.signInMethod)
    XCTAssertEqual(registry.storedAccounts.map(\.email), ["bob@x.com", "ann@x.com"], "last used first; a folder no account has isn't listed")
    XCTAssertEqual(registry.storedAccounts.last?.lastUsed, folder.created, "never used since it was made")
  }

  func testRemovingAnAccountDeletesItsDataButNeverTheOpenDataOrASignedInAccount() throws {
    let ann = try launch(session("dew_ann", cached: "ann"))
    try write("Dew.sqlite", "ann's", in: ann.folder)
    let web = folders.websiteDataDirectory
    try write("\(ann.folderName)/Cookies", "ann's logins", in: web)
    try write("\(ann.folderName).Isolated-2/Cookies", "ann's work", in: web)
    try write("Local State", "{}", in: web)
    XCTAssertThrowsError(try folders.removeAccount(folderNamed: ann.folderName, openFolder: ann.folderName)) {
      XCTAssertEqual($0 as? AccountDataFolders.RemoveError, .open)
    }
    XCTAssertThrowsError(try folders.removeAccount(folderNamed: ann.folderName, openFolder: nil)) {
      XCTAssertEqual($0 as? AccountDataFolders.RemoveError, .signedIn)
    }

    ann.signedOut(byUser: true)
    let nobody = try launch(nil)
    XCTAssertThrowsError(try folders.removeAccount(folderNamed: nobody.folderName, openFolder: nobody.folderName)) {
      XCTAssertEqual($0 as? AccountDataFolders.RemoveError, .open)
    }
    try folders.removeAccount(folderNamed: ann.folderName, openFolder: nobody.folderName)
    XCTAssertFalse(fm.fileExists(atPath: ann.folder.path), "taken away at once")
    XCTAssertEqual(nobody.storedAccounts, [])
    // Its Keychain items are the app's to delete next: those saved on it before ann took it (not adopted yet), and hers.
    let annsFolder = AccountDataFolders.thisMacSecrets(folderNamed: ann.folderName)
    XCTAssertEqual(folders.loadRegistry()?.secretsToDelete, [annsFolder, "ann"])
    folders.deleteRemoved()
    XCTAssertFalse(folders.hasRemovedData)
    XCTAssertFalse(fm.fileExists(atPath: web.appendingPathComponent(ann.folderName).path))
    XCTAssertFalse(fm.fileExists(atPath: web.appendingPathComponent("\(ann.folderName).Isolated-2").path))
    XCTAssertEqual(read("Local State", in: web), "{}", "Chromium's own files stay")
    _ = try folders.prepare()
    XCTAssertNil(folders.loadRegistry()?.websiteDataToDelete)
    XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Left over").path), "deleted, not put aside")
    // Ann signs in again before her Keychain items were deleted: a new, empty folder, and her items are hers again.
    XCTAssertEqual(folders.secretsStillToDelete(), [annsFolder, "ann"])
    XCTAssertEqual(nobody.place(accountID: "ann", email: "ann@x.com", token: "dew_ann2"), .here)
    XCTAssertNil(read("Dew.sqlite", in: nobody.folder))
    XCTAssertEqual(folders.loadRegistry()?.secretsToDelete, [annsFolder], "ann is back: her Keychain items aren't deleted, her old folder's still are")
    // A list that still names her (written before she came back) is never acted on.
    var stale = try XCTUnwrap(folders.loadRegistry())
    stale.secretsToDelete = ["ann", "bob"]
    try folders.save(stale)
    XCTAssertEqual(folders.secretsStillToDelete(), ["bob"])
    XCTAssertEqual(folders.loadRegistry()?.secretsToDelete, ["bob"])
    folders.secretsDeleted(["bob"])
    XCTAssertNil(folders.loadRegistry()?.secretsToDelete)
  }

  func testThisMacIsListedOnceUsedWithoutAnAccountUntilAnAccountTakesItAndNeverWhenKeptForASession() throws {
    let out = try launch(nil)
    XCTAssertNil(out.thisMac, "signed out but never skipped: not used without an account")
    // Skip for now chosen on it, as its own settings keep it: used.
    try PropertyListSerialization.data(fromPropertyList: ["signInSkipped": true], format: .binary, options: 0)
      .write(to: out.folder.appendingPathComponent(AccountDataFolders.settingsFileName))
    XCTAssertEqual(try launch(nil).thisMac?.folderName, out.folderName)
    try fm.removeItem(at: out.folder.appendingPathComponent(AccountDataFolders.settingsFileName))
    var unmarked = try XCTUnwrap(folders.loadRegistry())
    unmarked.folders = unmarked.folders.map { var f = $0; f.lastUsed = nil; return f }
    try folders.save(unmarked)
    XCTAssertNil(out.thisMac)
    // Or the Mac's settings (a build from before the skip was kept per folder).
    let skipped = try launch(nil, skipped: true)
    XCTAssertEqual(skipped.folderName, out.folderName, "Skip reopens the one folder no account has")
    XCTAssertEqual(skipped.thisMac?.folderName, out.folderName)
    // A new account signs in on it: what was done without an account is its own, listed by when it took it.
    XCTAssertEqual(skipped.place(accountID: "ann", email: "ann@x.com", token: "dew_ann"), .here)
    XCTAssertNil(skipped.thisMac)
    let ann = try XCTUnwrap(skipped.storedAccounts.first)
    XCTAssertEqual(ann.lastUsed, folders.loadRegistry()?.folder(of: "ann")?.claimed)
    // Logged out, then a session no launch placed opens the next one: kept for it, so it's no This Mac to list or remove.
    skipped.signedOut(byUser: true)
    let next = try launch(nil, skipped: true)
    XCTAssertEqual(next.thisMac?.folderName, next.folderName)
    let unplaced = try launch(session("dew_unplaced"))
    XCTAssertEqual(unplaced.folderName, next.folderName)
    XCTAssertNil(unplaced.thisMac)
    XCTAssertThrowsError(try folders.removeAccount(folderNamed: next.folderName, openFolder: nil)) {
      XCTAssertEqual($0 as? AccountDataFolders.RemoveError, .notFound)
    }
  }

  func testRemovingThisMacTakesItsFolderAndItsPasswordsAndTheNextSignedOutOpenIsEmpty() throws {
    let first = try launch(session("dew_ann", cached: "ann"))
    first.signedOut(byUser: true)
    let thisMac = try launch(nil, skipped: true)
    try write("Dew.sqlite", "this Mac's", in: thisMac.folder)
    try write("\(thisMac.folderName)/Cookies", "this Mac's logins", in: folders.websiteDataDirectory)
    // Ann's session is back (her own data opens), then the server ends it: the card over her data lists This Mac.
    XCTAssertEqual(thisMac.place(accountID: "ann", email: "ann@x.com", token: "dew_ann2"), .elsewhere)
    let ann = try launch(session("dew_ann2"))
    XCTAssertEqual(ann.ownerID, "ann")
    ann.signedOut(byUser: false)
    XCTAssertEqual(ann.thisMac?.folderName, thisMac.folderName)

    try folders.removeAccount(folderNamed: thisMac.folderName, openFolder: ann.folderName)
    XCTAssertFalse(fm.fileExists(atPath: thisMac.folder.path), "taken away at once")
    XCTAssertNil(ann.thisMac)
    let secrets = AccountDataFolders.thisMacSecrets(folderNamed: thisMac.folderName)
    XCTAssertEqual(folders.loadRegistry()?.secretsToDelete, [secrets], "the passwords saved on it are the app's to delete next")
    XCTAssertEqual(AccountDataFolders.thisMacFolder(ofSecrets: secrets), thisMac.folderName)
    XCTAssertNil(AccountDataFolders.thisMacFolder(ofSecrets: "ann"), "an account's entry")
    XCTAssertEqual(folders.secretsStillToDelete(), [secrets], "a folder never comes back")
    XCTAssertEqual(folders.loadRegistry()?.websiteDataToDelete, [thisMac.folderName])
    folders.deleteRemoved()
    XCTAssertFalse(fm.fileExists(atPath: folders.websiteDataDirectory.appendingPathComponent(thisMac.folderName).path))
    let fresh = try launch(nil)
    XCTAssertNotEqual(fresh.folderName, thisMac.folderName)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: fresh.folder.path), [])
  }

  func testWebsiteDataStillLoadedIsDeletedByTheNextLaunchNotSetAside() throws {
    let ann = try launch(session("dew_ann", cached: "ann"))
    ann.signedOut(byUser: true)
    let web = folders.websiteDataDirectory
    try write("\(ann.folderName)/Cookies", "ann's logins", in: web)
    // Log out just let go of ann's profile (Chromium may still have it loaded).
    var switching = folders!
    switching.websiteDataInUse = [ann.folderName]
    var registry = try switching.prepare()
    let nobody = AccountData(folders: switching, folder: try switching.folderForLaunch(nil, registry: &registry))
    try switching.removeAccount(folderNamed: ann.folderName, openFolder: nobody.folderName)
    switching.deleteRemoved()
    XCTAssertFalse(fm.fileExists(atPath: ann.folder.path), "the folder goes now")
    XCTAssertEqual(read("\(ann.folderName)/Cookies", in: web), "ann's logins", "left while it may be loaded")
    XCTAssertEqual(folders.loadRegistry()?.websiteDataToDelete, [ann.folderName])
    _ = try switching.prepare()
    XCTAssertEqual(read("\(ann.folderName)/Cookies", in: web), "ann's logins", "not while it's in use")

    _ = try folders.prepare()
    XCTAssertEqual(read("\(ann.folderName)/Cookies", in: web), "ann's logins", "the next launch doesn't delete it before its window")
    XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Left over").path), "never set aside as left over")
    folders.deleteRemoved()
    XCTAssertFalse(fm.fileExists(atPath: web.appendingPathComponent(ann.folderName).path), "the next launch deletes it after")
    _ = try folders.prepare()
    XCTAssertNil(folders.loadRegistry()?.websiteDataToDelete)
  }

  func testDeleteAccountsRemovalIsKeptInTheRegistryUntilAPrepareWithTheFolderClosedFinishesIt() throws {
    let ann = try launch(session("dew_ann", cached: "ann"))
    try write("Dew.sqlite", "ann's", in: ann.folder)
    let web = folders.websiteDataDirectory
    try write("\(ann.folderName)/Cookies", "ann's logins", in: web)
    ann.accountWasDeleted("ann", removeHere: true)
    XCTAssertEqual(folders.loadRegistry()?.foldersToRemove, [ann.folderName])
    XCTAssertEqual(read("Dew.sqlite", in: ann.folder), "ann's", "nothing goes while it's open")
    XCTAssertEqual(ann.storedAccounts, [], "and it isn't listed")

    // A quit or crash before the sign-out: the next launch, still signed in to it, doesn't take it away.
    _ = try folders.prepare()
    XCTAssertEqual(read("Dew.sqlite", in: ann.folder), "ann's", "never an account signed in here")
    XCTAssertEqual(folders.loadRegistry()?.foldersToRemove, [ann.folderName], "still asked for")

    // The sign-out's switch, Chromium still holding ann's profile: the folder goes, the website data waits.
    ann.signedOut(byUser: true)
    var switching = folders!
    switching.websiteDataInUse = [ann.folderName]
    var registry = try switching.prepare()
    XCTAssertFalse(fm.fileExists(atPath: ann.folder.path))
    XCTAssertNil(registry.folder(of: "ann"))
    XCTAssertNil(registry.foldersToRemove)
    XCTAssertEqual(registry.websiteDataToDelete, [ann.folderName])
    XCTAssertEqual(registry.secretsToDelete, [AccountDataFolders.thisMacSecrets(folderNamed: ann.folderName), "ann"])
    let nobody = AccountData(folders: switching, folder: try switching.folderForLaunch(nil, registry: &registry))
    XCTAssertNotEqual(nobody.folderName, ann.folderName)
    switching.deleteRemoved()
    XCTAssertFalse(switching.hasRemovedData)
    XCTAssertEqual(read("\(ann.folderName)/Cookies", in: web), "ann's logins", "not while it may be loaded")

    // The next launch deletes the rest; the app's Keychain deletions take the account off the list.
    _ = try folders.prepare()
    folders.deleteRemoved()
    XCTAssertFalse(fm.fileExists(atPath: web.appendingPathComponent(ann.folderName).path))
    XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Left over").path), "never set aside")
    folders.secretsDeleted([AccountDataFolders.thisMacSecrets(folderNamed: ann.folderName), "ann"])
    XCTAssertNil(folders.loadRegistry()?.secretsToDelete)
  }

  func testRemovingTakesTheFolderAwayInOneRenameSoAFileThatWontDeleteLeavesNoFolderAnAccountCouldOpen() throws {
    let ann = try launch(session("dew_ann", cached: "ann"))
    try write("Dew.sqlite", "ann's", in: ann.folder)
    let locked = ann.folder.appendingPathComponent("locked.db")
    try write("locked.db", "won't delete", in: ann.folder)
    try fm.setAttributes([.immutable: true], ofItemAtPath: locked.path)
    ann.signedOut(byUser: true)
    let nobody = try launch(nil)
    try folders.removeAccount(folderNamed: ann.folderName, openFolder: nobody.folderName)
    let held = try XCTUnwrap(try fm.contentsOfDirectory(at: root.appendingPathComponent("Accounts/.Removed"), includingPropertiesForKeys: nil).first)
    defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: held.appendingPathComponent("locked.db").path) }
    XCTAssertFalse(fm.fileExists(atPath: ann.folder.path), "nothing of it where it was")
    XCTAssertNil(folders.loadRegistry()?.folder(named: ann.folderName))
    folders.deleteRemoved()
    XCTAssertTrue(folders.hasRemovedData, "what won't delete stays out of reach")

    // A lost registry is rebuilt from the folders on disk: what's held isn't one of them, and nobody's opens as before.
    try fm.removeItem(at: root.appendingPathComponent("Accounts/accounts.json"))
    var rebuilt = try folders.prepare()
    XCTAssertNil(rebuilt.folder(of: "ann"))
    XCTAssertFalse(rebuilt.folders.contains { $0.name == ".Removed" })
    XCTAssertEqual(try folders.folderForLaunch(nil, registry: &rebuilt).name, nobody.folderName)

    // Once it can, the next try deletes it.
    try fm.setAttributes([.immutable: false], ofItemAtPath: held.appendingPathComponent("locked.db").path)
    folders.deleteRemoved()
    XCTAssertFalse(folders.hasRemovedData)
  }

  func testMachineSettingsAreReadWholeByDomainName() throws {
    // `AccountDataWiring` reads the Mac's settings by domain name: a `--settings-in-profile` file works as one.
    let path = root.appendingPathComponent("settings.plist").path
    let mac = try XCTUnwrap(UserDefaults(suiteName: path))
    mac.set("dark", forKey: "preferredColorScheme")
    mac.synchronize()
    XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: path)?["preferredColorScheme"] as? String, "dark")
  }

  func testTheRemoveQuestionReadsSyncFromTheAccountsOwnFolder() throws {
    let ann = try launch(session("dew_ann", cached: "ann"))
    ann.signedOut(byUser: true)
    XCTAssertEqual(folders.storedSync(folderNamed: ann.folderName), StoredSync(), "nothing kept: sync off, nothing known")

    let synced = Date(timeIntervalSince1970: 1_800_000_000)
    let settings: [String: Any] = [SyncService.Keys.syncsWorkspaces: true, SyncService.Keys.syncsCookies: false,
                                   SyncService.Keys.lastSync: synced.timeIntervalSince1970]
    try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0)
      .write(to: ann.folder.appendingPathComponent(AccountDataFolders.settingsFileName))
    let database = try AppDatabase.open(at: ann.folder.appendingPathComponent(AccountDataFolders.databaseFileName))
    var keys = LiveSyncState.HistoryKeys()
    keys.keyID = "key-1"
    keys.recoveryMade = 1_800_000_000_000
    keys.unsent = ["recovery"]
    try database.writer.write { db in
      for (k, pending) in [("a", "{}"), ("b", "{}"), ("c", nil)] {
        try LiveRecordRow(key: k, base: nil, pending: pending, held: nil, unapplied: false, shown: nil).insert(db)
      }
      try LiveMetaRecord(key: LiveMetaRecord.historyKeys, value: String(decoding: try JSONEncoder().encode(keys), as: UTF8.self)).insert(db)
    }
    database.close()
    XCTAssertEqual(folders.storedSync(folderNamed: ann.folderName),
                   StoredSync(workspaces: true, lastSync: synced, unsentChanges: 2, sealedKeyID: "key-1", recoveryMade: nil),
                   "a recovery code the server hasn't taken isn't a way back in yet")
  }

  func testTheRemoveQuestionSaysWhatSyncKeepsAndWhatReadingItAgainNeeds() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let hourAgo = now.addingTimeInterval(-3600)
    // (sync, words the sync line has)
    let lines: [(StoredSync, [String])] = [
      (StoredSync(), ["Sync is off", "only on this Mac."]),
      (StoredSync(workspaces: true), ["hasn't finished yet", "only on this Mac for now."]),
      (StoredSync(workspaces: true, cookies: true, lastSync: hourAgo, unsentChanges: 0), ["Sync is on. Last synced", "nothing left to sync"]),
      (StoredSync(workspaces: true, lastSync: hourAgo, unsentChanges: 12), ["12 changes haven't synced"]),
      (StoredSync(workspaces: true, lastSync: hourAgo), ["changes made after that are deleted"]),
    ]
    for (sync, words) in lines {
      let line = RemoveFromMac.syncLine(sync, now: now)
      for word in words { XCTAssertTrue(line.contains(word), "\(line) lacks \(word)") }
      XCTAssertNil(RemoveFromMac.keyLine(sync, iCloudKeyID: nil), "not encrypted: nothing about a key")
    }

    let sealed = StoredSync(workspaces: true, lastSync: hourAgo, unsentChanges: 0, sealedKeyID: "k")
    let withCode = StoredSync(workspaces: true, lastSync: hourAgo, unsentChanges: 0, sealedKeyID: "k", recoveryMade: hourAgo)
    // (sync, iCloud Keychain's key id, words the key line has; nil: no key line)
    let keys: [(StoredSync, String?, String?)] = [
      (sealed, "k", nil),
      (withCode, nil, "make sure you have your recovery code (made"),
      (withCode, "another", "make sure you have your recovery code (made"),
      (sealed, nil, "No recovery code was made"),
      (sealed, "another", "No recovery code was made"),
    ]
    for (sync, iCloud, words) in keys {
      let line = RemoveFromMac.keyLine(sync, iCloudKeyID: iCloud)
      if let words {
        XCTAssertTrue(line?.contains(words) == true, "\(String(describing: line)) lacks \(words)")
        XCTAssertTrue(line?.contains("other device") == true || line?.contains("another device") == true,
                      "never claims no other device has the key")
      } else {
        XCTAssertNil(line, "iCloud Keychain has the key: nothing to warn about")
      }
    }
  }

  func testRemovingAnAccountDeletesThisMacsSyncKeysNeverICloudKeychainsCopy() throws {
    let keychain = FakeKeychain()
    let store = KeychainSyncKeyStore(keychain: keychain)
    let (ann, bob) = ("ANN", "BOB")
    let old = SyncKey.random(account: ann)
    try store.save(old, account: ann)
    try store.setAside(old, account: ann)
    try store.save(SyncKey.random(account: ann), account: ann)
    try store.save(SyncKey.random(account: bob), account: bob)
    // iCloud Keychain's copy, as the Mac app writes it.
    keychain.seed([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: KeychainSyncKeyStore.service,
                   kSecAttrAccount as String: ann, kSecAttrSynchronizable as String: true, kSecValueData as String: old.data])
    store.deleteKeptOnlyHere(account: ann)
    XCTAssertNil(try store.load(account: ann))
    XCTAssertNil(try store.loadAside(account: ann, keyID: old.id))
    XCTAssertNotNil(try store.load(account: bob), "another account's key stays")
    XCTAssertTrue(keychain.items.contains { $0.attributes[kSecAttrAccount as String] as? String == ann
      && $0.attributes[kSecAttrSynchronizable as String] as? Bool == true }, "iCloud Keychain's copy stays")

    // Dev copies keep keys in files: the same.
    let files = FileSyncKeyStore(directory: root)
    try files.save(old, account: ann)
    try files.setAside(old, account: ann)
    try files.save(SyncKey.random(account: ann), account: ann)
    try files.save(SyncKey.random(account: bob), account: bob)
    files.deleteKeptOnlyHere(account: ann)
    XCTAssertNil(try files.load(account: ann))
    XCTAssertNil(try files.loadAside(account: ann, keyID: old.id))
    XCTAssertNotNil(try files.load(account: bob))
  }
}

/// A session against the open account folder (`DewAccount.accountData`).
@MainActor
final class DewAccountDataTests: XCTestCase {
  private var transport: FakeDewTransport!
  private var defaults: UserDefaults!
  private var suite: String!
  private var root: URL!
  private var folders: AccountDataFolders!

  override func setUp() async throws {
    transport = FakeDewTransport()
    suite = "dew-account-data-tests-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)
    root = FileManager.default.temporaryDirectory.appendingPathComponent("account-data-\(UUID().uuidString)", isDirectory: true)
    folders = AccountDataFolders(root: root)
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: root)
  }

  private func open(_ session: AccountDataFolders.StoredSession?) throws -> AccountData {
    var registry = try folders.prepare()
    return AccountData(folders: folders, folder: try folders.folderForLaunch(session, registry: &registry))
  }

  private func account(store: MemoryDewTokenStore, data: AccountData) -> DewAccount {
    let account = DewAccount(api: DewAPIClient(config: DewTestConfig.config, transport: transport), tokenStore: store, defaults: defaults)
    account.accountData = data
    return account
  }

  private func serve(id: String, email: String, token: String) {
    let user = DewTestConfig.user(id: id, email: email, name: "Someone")
    transport.set("POST", "/v1/auth/email/start", .json(["sent": true, "expiresIn": 600], status: 202))
    transport.set("POST", "/v1/auth/email/verify", .json(["token": token, "user": user, "isNew": false]))
    transport.set("POST", "/v1/auth/logout", Response204.value)
    transport.set("GET", "/v1/me", .json(DewTestConfig.me(user: user)))
  }

  private func signIn(_ account: DewAccount, email: String) async {
    await account.signIn(email: email)
    await account.submitCode("123456")
  }

  func testFirstSignInTakesTheFolderNoAccountHas() async throws {
    let data = try open(nil)
    let a = account(store: MemoryDewTokenStore(), data: data)
    XCTAssertFalse(a.ownsOpenData)
    serve(id: "ann", email: "ann@x.com", token: "dew_ann")
    await signIn(a, email: "ann@x.com")
    XCTAssertTrue(a.isSignedIn)
    XCTAssertEqual(data.ownerID, "ann")
    XCTAssertTrue(a.ownsOpenData)
  }

  func testSigningInToAnotherAccountOpensItsOwnDataInstead() async throws {
    let data = try open(nil)
    let store = MemoryDewTokenStore()
    let a = account(store: store, data: data)
    serve(id: "ann", email: "ann@x.com", token: "dew_ann")
    await signIn(a, email: "ann@x.com")
    var opened = 0
    var signedOut = 0
    data.openElsewhere = { opened += 1 }
    a.onSignedOut = { signedOut += 1 }

    serve(id: "bob", email: "bob@x.com", token: "dew_bob")
    await signIn(a, email: "bob@x.com")
    XCTAssertEqual(opened, 1, "the app opens bob's data instead (in place)")
    XCTAssertFalse(a.isSignedIn, "bob is never signed in on ann's data")
    XCTAssertFalse(a.ownsOpenData)
    XCTAssertNil(a.token)
    XCTAssertEqual(signedOut, 1, "what ran for ann (sync) stops")
    XCTAssertEqual(store.load(), "dew_bob", "bob's session is kept for the switch that opens his data")
    XCTAssertEqual(data.ownerID, "ann")
    XCTAssertEqual(folders.loadRegistry()?.signedIn?.accountID, "bob")
    let cached = defaults.data(forKey: DewAccount.profileDefaultsKey).flatMap { try? JSONDecoder().decode(DewAccount.Profile.self, from: $0) }
    XCTAssertEqual(cached?.userID, "bob")
    // The switch (as a launch would) opens bob's own folder.
    let next = try open(.init(tokenDigest: AccountDataFolders.digest(token: "dew_bob"), cachedAccountID: "bob", cachedEmail: nil))
    XCTAssertEqual(next.ownerID, "bob")
  }

  func testAStoredSessionIsPlacedByItsCheckIn() async throws {
    // Ann's folder exists; a session no launch recorded opens the folder no account has, and isn't trusted with it…
    let ann = try open(.init(tokenDigest: AccountDataFolders.digest(token: "dew_ann"), cachedAccountID: "ann", cachedEmail: nil))
    let unknown = try open(.init(tokenDigest: AccountDataFolders.digest(token: "dew_ann_new"), cachedAccountID: "ann", cachedEmail: nil))
    XCTAssertNotEqual(unknown.folderName, ann.folderName)
    let store = MemoryDewTokenStore(token: "dew_ann_new")
    defaults.set(try JSONEncoder().encode(DewAccount.Profile(userID: "ann", email: "ann@x.com")), forKey: DewAccount.profileDefaultsKey)
    let a = account(store: store, data: unknown)
    XCTAssertTrue(a.isSignedIn)
    XCTAssertFalse(a.ownsOpenData, "nothing syncs before the check-in says whose session it is")
    var opened = 0
    unknown.openElsewhere = { opened += 1 }
    // …until the check-in names ann, who has a folder: her data opens in a new launch.
    serve(id: "ann", email: "ann@x.com", token: "dew_ann_new")
    await a.checkIn()
    XCTAssertEqual(opened, 1)
    XCTAssertFalse(a.isSignedIn)
    XCTAssertEqual(store.load(), "dew_ann_new")
    XCTAssertNil(unknown.ownerID)
    XCTAssertEqual(try open(.init(tokenDigest: AccountDataFolders.digest(token: "dew_ann_new"), cachedAccountID: nil, cachedEmail: nil)).folderName,
                   ann.folderName)
  }

  func testAStoredSessionForAnAccountWithoutAFolderTakesTheOpenOne() async throws {
    let data = try open(.init(tokenDigest: AccountDataFolders.digest(token: "dew_x"), cachedAccountID: nil, cachedEmail: nil))
    let a = account(store: MemoryDewTokenStore(token: "dew_x"), data: data)
    XCTAssertFalse(a.ownsOpenData)
    serve(id: "cat", email: "cat@x.com", token: "dew_x")
    await a.checkIn()
    XCTAssertTrue(a.isSignedIn)
    XCTAssertEqual(data.ownerID, "cat")
    XCTAssertTrue(a.ownsOpenData)
  }

  func testASignInThatCantBeRecordedIsRefusedWithoutARelaunch() async throws {
    let data = try open(nil)
    let store = MemoryDewTokenStore()
    let a = account(store: store, data: data)
    var relaunches = 0
    data.openElsewhere = { relaunches += 1 }
    let accounts = folders.accountsDirectory
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: accounts.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: accounts.path) }
    serve(id: "ann", email: "ann@x.com", token: "dew_ann")
    await signIn(a, email: "ann@x.com")
    XCTAssertFalse(a.isSignedIn)
    XCTAssertEqual(relaunches, 0, "no relaunch: the next launch couldn't tell whose the session is")
    XCTAssertNil(store.load(), "the session isn't kept")
    XCTAssertEqual(a.codeError, DewAccount.dataUnavailableMessage)
    for _ in 0..<50 where transport.requests("POST", "/v1/auth/logout").isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
    XCTAssertFalse(transport.requests("POST", "/v1/auth/logout").isEmpty, "and it ends on the server")
  }

  func testAnUnplacedSignInIsAnErrorToRetryNotAnAnswer() {
    // Not the server's answer: callers that retry (`DewAPIError.from`) read it as one to retry.
    guard case .transport = DewAPIError.from(AccountDataUnavailableError()) else { return XCTFail("not retryable") }
    XCTAssertEqual(DewAccount.signInFailureMessage(AccountDataUnavailableError(), code: true), DewAccount.dataUnavailableMessage)
  }

  func testAStoredSessionThatCantBePlacedStaysWithoutRelaunching() async throws {
    let data = try open(.init(tokenDigest: AccountDataFolders.digest(token: "dew_x"), cachedAccountID: nil, cachedEmail: nil))
    let a = account(store: MemoryDewTokenStore(token: "dew_x"), data: data)
    var relaunches = 0
    data.openElsewhere = { relaunches += 1 }
    let accounts = folders.accountsDirectory
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: accounts.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: accounts.path) }
    serve(id: "cat", email: "cat@x.com", token: "dew_x")
    await a.checkIn()
    await a.checkIn()
    XCTAssertEqual(relaunches, 0)
    XCTAssertFalse(a.ownsOpenData, "nothing of the account's is synced on data it doesn't own")
    XCTAssertEqual(a.lastError, DewAccount.dataUnavailableMessage)
    // "Reset account" refreshes it the same way: not placed, and not logged out either (the server didn't end it).
    do { _ = try await a.refreshUser(); XCTFail("not placed") } catch {}
    XCTAssertTrue(a.isSignedIn)
    XCTAssertEqual(a.token, "dew_x")
    XCTAssertNil(a.signedOutReason)
  }

  func testASignedInAccountIsKeptForTheSignInCardsListAndADeletedOneIsnt() async throws {
    let data = try open(nil)
    let a = account(store: MemoryDewTokenStore(), data: data)
    serve(id: "ann", email: "ann@x.com", token: "dew_ann")
    await signIn(a, email: "ann@x.com")
    let ann = try XCTUnwrap(data.storedAccounts.first)
    XCTAssertEqual(ann.accountID, "ann")
    XCTAssertEqual(ann.name, "Someone", "the name the server gave")
    XCTAssertEqual(ann.signInMethod, .email)
    a.logOut()
    XCTAssertNil(a.profile)
    XCTAssertEqual(data.storedAccounts.map(\.name), ["Someone"], "still known after Log out")

    serve(id: "ann", email: "ann@x.com", token: "dew_ann2")
    await signIn(a, email: "ann@x.com")
    transport.set("DELETE", "/v1/me", Response204.value)
    try await a.deleteAccount()
    XCTAssertFalse(a.isSignedIn)
    XCTAssertEqual(data.storedAccounts, [], "a deleted account isn't one to sign back in to")
  }

  func testLogOutOpensNoAccountsDataAndAnEndedSessionKeepsTheCard() async throws {
    let data = try open(nil)
    let a = account(store: MemoryDewTokenStore(), data: data)
    serve(id: "ann", email: "ann@x.com", token: "dew_ann")
    await signIn(a, email: "ann@x.com")
    var relaunches = 0
    data.signedOutByUser = { relaunches += 1 }

    // The server ends the session: signed out here, the data stays open behind the sign-in card.
    transport.set("GET", "/v1/me", .json(["error": ["code": "unauthorized", "message": "Sign in again."]], status: 401))
    await a.checkIn()
    XCTAssertFalse(a.isSignedIn)
    XCTAssertEqual(relaunches, 0)
    XCTAssertNil(folders.loadRegistry()?.signedIn)
    // Ann signs back in here: her data, no relaunch.
    serve(id: "ann", email: "ann@x.com", token: "dew_ann2")
    await signIn(a, email: "ann@x.com")
    XCTAssertTrue(a.ownsOpenData)

    a.logOut()
    XCTAssertEqual(relaunches, 1, "Log out opens no account's data")
    XCTAssertNil(folders.loadRegistry()?.signedIn)
  }
}
