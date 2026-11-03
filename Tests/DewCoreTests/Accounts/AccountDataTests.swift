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
    try write("dew-account.token", "dew_old")
  }

  private func session(_ token: String, cached: String? = nil) -> AccountDataFolders.StoredSession {
    .init(tokenDigest: AccountDataFolders.digest(token: token), cachedAccountID: cached, cachedEmail: cached.map { "\($0)@x.com" })
  }

  /// One launch: prepare, then choose (as `AccountDataWiring.open`).
  private func launch(_ session: AccountDataFolders.StoredSession?, settings: [String: Any]? = nil) throws -> AccountData {
    var registry = try folders.prepare(machineSettings: settings)
    return AccountData(folders: folders, folder: try folders.folderForLaunch(session, registry: &registry))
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

  func testDataFromBeforeAccountsMovesIntoAFolderAndTheMacsFilesStay() throws {
    try writeLegacyProfile()
    let data = try launch(nil, settings: ["preferredColorScheme": "dark", "dewAgentModel": "default"])
    XCTAssertEqual(folders.loadRegistry()?.folder(named: data.folderName)?.fromBeforeAccounts, true)
    XCTAssertNil(data.ownerID)
    XCTAssertEqual(read("Dew.sqlite", in: data.folder), "library")
    XCTAssertEqual(websiteCookies(data), "cookies")
    XCTAssertTrue(fm.fileExists(atPath: data.folder.appendingPathComponent("Favicons/a.png").path))
    XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: root.path)), ["Accounts", "Dew.lock", "dew-account.token"])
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

  // MARK: Fixes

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

  // MARK: Further fixes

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

  // MARK: More fixes

  func testACopyCutShortIsMadeAgainNotOpenedHalfDone() throws {
    try writeLegacyProfile()
    let chromium = root.appendingPathComponent("Chromium")
    // A launch that had to copy the engine's profile (it wouldn't move) was quit midway.
    let name = UUID().uuidString
    var registry = AccountDataFolders.Registry()
    registry.folders = [.init(name: name, fromBeforeAccounts: true, state: .moving)]
    try folders.save(registry)
    try write(".copying-Chromium/Default/Preferences", "half", in: folders.folderURL(name))
    try fm.setAttributes([.immutable: true], ofItemAtPath: chromium.path)
    defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: chromium.path) }

    let data = try launch(session("dew_ann", cached: "ann"))
    XCTAssertEqual(websiteCookies(data), "cookies", "the whole copy, with its cookie store")
    let names = try fm.contentsOfDirectory(atPath: data.folder.path)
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
                                 "dewAgentModel": "default", "deviceID": "dev", "dewAccount.profile": Data("p".utf8),
                                 "firstLaunchIntroPlayed": true, "SULastCheckTime": 1.0, "crashReports.lastRun": Data("r".utf8)]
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
    for key in ["deviceID", "dewAccount.profile", "firstLaunchIntroPlayed", "SULastCheckTime", "crashReports.lastRun"] {
      XCTAssertNotNil(mac.object(forKey: key), key)
    }
    XCTAssertEqual(Preferences(defaults: account).prefer60FPS, false, "120 FPS is read from the account's settings")
  }

  // MARK: Website data (one Chromium root, each account's profiles named after its folder)

  func testAFoldersOwnChromiumProfileMovesToTheEnginesRoot() throws {
    let data = try launch(nil)
    let chromium = data.folder.appendingPathComponent("Chromium")
    try write("Default/Cookies", "ann's logins", in: chromium)
    try write("Default/Extensions/abc/1.0_0/manifest.json", "{}", in: chromium)
    try write("Isolated-0123/Cookies", "work logins", in: chromium)
    try write("dew-media-origins.plist", "media", in: chromium)
    try write("Deleted Profiles.plist", "deleted", in: chromium)
    try write("Local State", "{}", in: chromium)
    try write("GrShaderCache/data_0", "shaders", in: chromium)
    let again = try launch(nil)
    XCTAssertEqual(again.folderName, data.folderName)
    let web = folders.websiteDataDirectory
    XCTAssertEqual(read("\(data.folderName)/Cookies", in: web), "ann's logins", "the shared profile is named after the folder")
    XCTAssertTrue(fm.fileExists(atPath: web.appendingPathComponent("\(data.folderName)/Extensions/abc/1.0_0/manifest.json").path),
                  "its extensions go with it")
    XCTAssertEqual(read("\(data.folderName).Isolated-0123/Cookies", in: web), "work logins", "a workspace's own profile, prefixed")
    XCTAssertEqual(read("\(data.folderName)/dew-media-origins.plist", in: web), "media", "the engine's files about the profiles")
    XCTAssertEqual(read("\(data.folderName)/Deleted Profiles.plist", in: web), "deleted")
    XCTAssertFalse(fm.fileExists(atPath: chromium.path), "nothing of Chromium is left in the folder")
    // Chromium's Mac-wide files are put aside, not deleted, and never in another account's reach.
    let aside = try fm.contentsOfDirectory(at: root.appendingPathComponent("Left over"), includingPropertiesForKeys: nil)
    XCTAssertTrue(aside.contains { read("\(data.folderName) Chromium/Local State", in: $0) == "{}" })
    XCTAssertNil(folders.loadRegistry()?.folder(named: AccountDataFolders.websiteDataDirectoryName), "the engine's root is no account folder")
  }

  func testTheDataFromBeforeAccountsTakesItsProfileToTheEnginesRoot() throws {
    try writeLegacyProfile()
    let data = try launch(nil)
    XCTAssertEqual(websiteCookies(data), "cookies", "the root's profile is the folder's, named after it")
    XCTAssertFalse(fm.fileExists(atPath: data.folder.appendingPathComponent("Chromium").path))
  }

  func testAProfileAlreadyInTheEnginesRootStaysAndTheFoldersOwnIsPutAside() throws {
    let data = try launch(nil)
    try write("\(data.folderName)/Cookies", "the engine's", in: folders.websiteDataDirectory)
    try write("Chromium/Default/Cookies", "older", in: data.folder)
    try write("Chromium/Isolated-9/Cookies", "work", in: data.folder)
    _ = try launch(nil)
    XCTAssertEqual(websiteCookies(data), "the engine's", "never overwritten")
    XCTAssertEqual(read("\(data.folderName).Isolated-9/Cookies", in: folders.websiteDataDirectory), "work", "the rest still moved")
    let aside = try fm.contentsOfDirectory(at: root.appendingPathComponent("Left over"), includingPropertiesForKeys: nil)
    XCTAssertTrue(aside.contains { read("\(data.folderName) Chromium/Default/Cookies", in: $0) == "older" }, "kept, out of reach")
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

  func testMachineSettingsAreReadWholeByDomainName() throws {
    // `AccountDataWiring` reads the Mac's settings by domain name: a `--settings-in-profile` file works as one.
    let path = root.appendingPathComponent("settings.plist").path
    let mac = try XCTUnwrap(UserDefaults(suiteName: path))
    mac.set("dark", forKey: "preferredColorScheme")
    mac.synchronize()
    XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: path)?["preferredColorScheme"] as? String, "dark")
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
    // The launch-time sign-in gives up only on the server's answers: this one is retried.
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
